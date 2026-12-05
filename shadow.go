package main

// Running Claude for a topic's picks, and the shadow: a second model given
// the same prompt and tools, whose picks are only written down
// (surface/shadow.jsonl) to see whether it could take over.

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// claudeBin is the claude command; tests point it at a fake.
var claudeBin = "claude"

type pickedCard struct {
	Key   string `json:"key"`
	Title string `json:"title"`
	Body  string `json:"body"`
	Why   string `json:"why"`
	Link  string `json:"link,omitempty"`
	Level string `json:"level"`
	Date  string `json:"date,omitempty"`
}

type pickedSet struct {
	Cards []pickedCard `json:"cards"`
	Note  string       `json:"note"`
}

// toolResult is one tool call's answer, kept so every link a model gives can
// be checked against what it actually saw.
type toolResult struct {
	ID      string          `json:"tool_use_id"`
	Content json.RawMessage `json:"content"`
	IsError bool            `json:"is_error,omitempty"`
}

type claudeRun struct {
	Model  string
	Picked pickedSet
	Cost   float64
	Tools  []toolResult
}

// runClaude runs one look: the topic's tools only, the picks schema, a $1
// budget, and stream-json so the tool results come back too.
func runClaude(ctx context.Context, model, look, prompt string) (claudeRun, error) {
	run := claudeRun{Model: model}
	// Only the tools the look needs: the Rex community server, or web search
	// and fetch. Nothing that runs commands or touches files.
	mcp, tools, allowed := `{"mcpServers":{}}`, "WebSearch,WebFetch", "WebSearch,WebFetch"
	if look == "rex" {
		mcp = `{"mcpServers":{"superlogical":{"type":"http","url":"https://www.superlogical.com/rex/community-mcp"}}}`
		tools, allowed = "", "mcp__superlogical"
	}
	cmd := exec.CommandContext(ctx, claudeBin, "-p", "--model", model, "--tools", tools,
		"--strict-mcp-config", "--mcp-config", mcp, "--allowedTools", allowed,
		"--no-session-persistence", "--output-format", "stream-json", "--verbose",
		"--json-schema", rexSchema, "--max-budget-usd", "1")
	cmd.Dir = surfaceDir()
	os.MkdirAll(cmd.Dir, 0o755)
	cmd.Stdin = strings.NewReader(prompt)
	out, err := cmd.Output()
	if err != nil {
		msg := err.Error()
		if ee, ok := err.(*exec.ExitError); ok && len(ee.Stderr) > 0 {
			msg = strings.TrimSpace(string(ee.Stderr))
		}
		if ctx.Err() != nil {
			msg = "Claude took too long"
		}
		return run, fmt.Errorf("claude: %s", msg)
	}
	return parseStream(out, run)
}

// parseStream reads claude's stream-json: tool results from the user turns,
// the picks and cost from the result line.
func parseStream(out []byte, run claudeRun) (claudeRun, error) {
	var res *struct {
		Result     string          `json:"result"`
		Structured json.RawMessage `json:"structured_output"`
		IsError    bool            `json:"is_error"`
		Cost       float64         `json:"total_cost_usd"`
	}
	sc := bufio.NewScanner(bytes.NewReader(out))
	sc.Buffer(make([]byte, 1<<20), 64<<20)
	for sc.Scan() {
		var line struct {
			Type    string `json:"type"`
			Message struct {
				Content json.RawMessage `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(sc.Bytes(), &line) != nil {
			continue
		}
		switch line.Type {
		case "user":
			var blocks []struct {
				Type string `json:"type"`
				toolResult
			}
			if json.Unmarshal(line.Message.Content, &blocks) == nil {
				for _, b := range blocks {
					if b.Type == "tool_result" {
						run.Tools = append(run.Tools, b.toolResult)
					}
				}
			}
		case "result":
			json.Unmarshal(sc.Bytes(), &res)
		}
	}
	if res == nil {
		return run, fmt.Errorf("claude gave no result")
	}
	run.Cost = res.Cost
	if res.IsError {
		return run, fmt.Errorf("claude: %s", res.Result)
	}
	raw := []byte(res.Structured)
	if len(raw) == 0 || string(raw) == "null" {
		raw = []byte(res.Result)
	}
	if err := json.Unmarshal(raw, &run.Picked); err != nil {
		return run, fmt.Errorf("claude's picks didn't parse: %v", err)
	}
	return run, nil
}

type shadowSide struct {
	Model   string       `json:"model"`
	Cards   []pickedCard `json:"cards"`
	Note    string       `json:"note"`
	CostUSD float64      `json:"cost_usd"`
	Tools   int          `json:"tool_results"`
	Err     string       `json:"error,omitempty"`
}

type shadowPair struct {
	At           time.Time  `json:"at"`
	Topic        string     `json:"topic"`
	PromptSHA256 string     `json:"prompt_sha256"`
	Versions     string     `json:"rex_versions,omitempty"`
	Main         shadowSide `json:"main"`
	Shadow       shadowSide `json:"shadow"`
	ToolsPath    string     `json:"tools_path"` // both runs' tool results
}

func shadowDir() string { return filepath.Join(surfaceDir(), "shadow") }

// shadowRun runs the topic's shadow model on the same prompt and writes the
// pair down. It never touches the cards, the page or Handled, and nothing it
// does can fail the main run.
func shadowRun(t SurfaceTopic, prompt, versions string, main claudeRun) {
	defer func() { recover() }()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Minute)
	defer cancel()
	at := time.Now()
	sh, err := runClaude(ctx, t.ShadowModel, t.Look, prompt)
	note := sh.Picked.Note
	if err != nil {
		note = err.Error()
	}
	logRun(t.Key, t.ShadowModel, sh.Cost, len(sh.Picked.Cards), note, true)
	writeShadow(t, prompt, versions, at, main, sh, err)
}

func writeShadow(t SurfaceTopic, prompt, versions string, at time.Time, main, sh claudeRun, shErr error) error {
	sum := sha256.Sum256([]byte(prompt))
	os.MkdirAll(shadowDir(), 0o755)
	toolsPath := filepath.Join(shadowDir(), at.Format("20060102-150405")+"-"+t.Key+".json")
	tb, _ := json.Marshal(map[string][]toolResult{"main": main.Tools, "shadow": sh.Tools})
	if err := os.WriteFile(toolsPath, tb, 0o644); err != nil {
		return err
	}
	side := func(r claudeRun) shadowSide {
		return shadowSide{Model: r.Model, Cards: r.Picked.Cards, Note: r.Picked.Note, CostUSD: r.Cost, Tools: len(r.Tools)}
	}
	p := shadowPair{At: at, Topic: t.Key, PromptSHA256: hex.EncodeToString(sum[:]), Versions: versions,
		Main: side(main), Shadow: side(sh), ToolsPath: toolsPath}
	if shErr != nil {
		p.Shadow.Err = shErr.Error()
	}
	f, err := os.OpenFile(filepath.Join(surfaceDir(), "shadow.jsonl"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return err
	}
	defer f.Close()
	b, _ := json.Marshal(p)
	_, err = f.Write(append(b, '\n'))
	return err
}
