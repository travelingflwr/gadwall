# Gadwall for Linux

Your coding agents and their conversations in a window of their own, made for
[Omarchy](https://omarchy.org): it follows the theme, the language and the
window corners as they change.

The agents are the Claude Code sessions you already have running in Rex.
Whoever needs you is at the top, and ended sessions are folded away at the
bottom. A message is typed into the agent's own tab,
as if you had typed it there; nothing runs headless (`claude -p`).

| Key | What it does |
| --- | --- |
| Enter, Shift+Enter | Send, new line |
| Ctrl+↑, Ctrl+↓ | Previous or next agent |
| Ctrl+. | Stop what the agent is doing |
| Ctrl+Y | Allow what it asks, or send your answer |
| Ctrl+D | Deny it |
| Ctrl+1 to Ctrl+9 | Pick an answer to its question |
| Ctrl+N | New thread |
| Ctrl+E | Show or hide ended sessions |
| Ctrl+P | Devices |
| F1 | Show the shortcuts |
| Ctrl+Q | Quit |

It reads from [agentpad](https://github.com/travelingflwr/agentpad)'s bridge.
If the bridge isn't running, the window offers to start
it (`agentpad serve install`). Sessions show up once agentpad's hooks are
installed (`agentpad install`).

When an agent wants to do something, the window shows all of it with Allow and
Deny underneath. Allow waits until you've seen it to the end, and anything
destructive or remembered asks twice. Rex keeps its own prompt up meanwhile;
whichever you answer first counts. A question from Claude comes here while
you're looking at this window, and goes back to Rex a few seconds after you
look away. An answer in your own words still has to be typed in Rex.

## Install

It needs agentpad 0.11 or later. On Omarchy, or any Arch Linux, download
`PKGBUILD` from the [latest release](https://github.com/travelingflwr/gadwall/releases)
into an empty folder, and there:

    makepkg -si

That builds it on your computer and installs it as a package, which
`sudo pacman -R gadwall` takes away again. Elsewhere, see
[Building](#building). New thread also needs `gad`, from the top of this
repository.

## New threads

New thread (Ctrl+N) opens a Rex tab in the folder you pick and starts `claude`
there, through `gad threads new`. The tab goes in the Rex session named after
the folder, made if there's none. It works on this computer only.

## Several computers

Devices (Ctrl+P) works in both directions:

- **Follow another computer.** Run `agentpad serve pair` there and paste the
  link it prints. Its agents join the list, marked with its name. You can read,
  answer and stop them; to send messages too, run `agentpad serve trust ID`
  there, with the ID that Devices shows. The key to it is kept in
  `~/.local/state/gadwall/machines.json`, readable only by you, and is only
  ever sent over HTTPS or Tailscale.
- **Let a device reach this one.** It shows a code to scan or a link to copy,
  who is paired, and who may type. The iPhone and iPad app can follow several
  computers too.

## In the bar

`plugin/` is a widget for Omarchy's bar: a duck, and how many agents need you
when any do. A click opens Gadwall. It listens to `gadwall --watch`, which
prints the counts as JSON whenever they change.

    cp -r plugin ~/.config/omarchy/plugins/travelingflwr.gadwall  # from the package: /usr/share/gadwall/plugin
    omarchy bar put travelingflwr.gadwall --section right

## Look

It follows [Plumage](https://github.com/travelingflwr/plumage)'s STYLE.md. The
rules are in `src/Plumage.qml`: the states and their colors, the text, the edges.

## Building

    bin/build
    bin/test
    cmake --install build --prefix ~/.local

It needs CMake, a C++ compiler and Qt 6 (base, declarative, svg, wayland).
To try it on made-up agents, run `agentpad serve --demo` with no other bridge
running, then start the app with
`XDG_STATE_HOME=~/.local/state/agentpad-demo/state`. The demo asks Tailscale
for an HTTPS certificate like the real bridge does.
