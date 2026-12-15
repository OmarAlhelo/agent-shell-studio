# agent-shell-studio

A cleaner look for [agent-shell](https://github.com/xenodium/agent-shell)
conversations in Emacs.

![A conversation with agent-shell-studio and the catppuccin theme](images/screenshot.png)

- A thin line starts each of your prompts, and plain names replace the filled
  badges.
- Tool calls, thoughts and plans step back, so the replies stand out.
- Color in the activity means something: running or failed.
- A one-line header: agent, model, mode, project, context used and status. Click
  the model or the mode to change it. What does not fit is left out.
- Code blocks get syntax colors in more languages, like `bash`, and those that
  only have a tree-sitter mode, like Go or TypeScript.
- Colors are derived from the current theme, and follow it when it changes.

It only changes how things are drawn, never the conversation's text.

## Installation

Requires Emacs 29.1, agent-shell, and
[nerd-icons](https://github.com/rainstormstudio/nerd-icons.el) with its font
(`M-x nerd-icons-install-fonts`).

```elisp
(use-package agent-shell-studio
  :vc (:url "https://github.com/OmarAlhelo/agent-shell-studio" :rev :newest)
  :after agent-shell
  :config (agent-shell-studio-mode 1))
```

`:vc` needs Emacs 30; on Emacs 29, clone the repository and use `:load-path`.

`M-x agent-shell-studio-mode` turns it off and brings the previous look back.
Tool calls, plans and code blocks already drawn keep their look.

## Configuration

| Option | Default | |
| :-- | :-- | :-- |
| `agent-shell-studio-user-name` | `"You"` | name above your prompts |
| `agent-shell-studio-header` | `t` | use the one-line header |
| `agent-shell-studio-languages` | | mode that colors each language, like `sh` for `bash` |
| `agent-shell-studio-highlight-line` | `nil` | keep `global-hl-line-mode` in conversations |
| `agent-shell-studio-line-spacing` | `nil` | extra space between lines; leaves gaps in table borders |
| `agent-shell-studio-tool-icons` | | icon of each kind of tool call |

Set them before turning the mode on, or turn it off and on again. The faces are
in `M-x customize-group RET agent-shell-studio`.

While the mode is on, it sets `agent-shell-chat-label-function`,
`agent-shell-status-kind-label-function` and `agent-shell-header-style`.

## Development

`make` compiles the package and runs the tests. They use real agent-shell
sessions, with `test/fake-agent.py` in place of an agent (needs `python3`).

The header relies on internal functions of agent-shell, which an update may
rename; a test checks for the main one.
