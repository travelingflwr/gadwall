# Gadwall for Linux

Your coding agents and their conversations in a window of their own, made for
[Omarchy](https://omarchy.org): it follows the theme, the language and the
window corners as they change.

The agents are the Claude Code sessions you already have running in Rex.
Whoever needs you is at the top. A message is typed into the agent's own tab,
as if you had typed it there; nothing runs headless (`claude -p`).

| Key | What it does |
| --- | --- |
| Enter, Shift+Enter | Send, new line |
| Ctrl+↑, Ctrl+↓ | Previous or next agent |
| Ctrl+. | Stop what the agent is doing |
| F1 | Show the shortcuts |
| Ctrl+Q | Quit |

It reads from [agentpad](https://github.com/travelingflwr/agentpad)'s bridge,
on this computer only. If the bridge isn't running, the window offers to start
it (`agentpad serve install`). Sessions show up once agentpad's hooks are
installed (`agentpad install`).

Not here yet: answering approvals and questions, and starting a thread. Do
those in Rex.

## Building

    bin/build
    bin/test
    cmake --install build --prefix ~/.local

It needs CMake, a C++ compiler and Qt 6 (base, declarative, svg, wayland).
To try it on made-up agents, run `agentpad serve --demo` with no other bridge
running, then start the app with
`XDG_STATE_HOME=~/.local/state/agentpad-demo/state`. The demo asks Tailscale
for an HTTPS certificate like the real bridge does.
