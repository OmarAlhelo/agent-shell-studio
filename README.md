# agent-shell-studio

A cleaner look for [agent-shell](https://github.com/xenodium/agent-shell)
conversations in Emacs.

![A conversation with agent-shell-studio and the catppuccin theme](images/screenshot.png)

- A thin line with your icon and a number starts each turn, and your prompts are
  in a tinted box with a bar at its left, easy to spot when you scroll and to tell
  from code.
- Markdown in your prompts gets the colors it has in replies, and all you typed
  stays visible.
- When the agent fails, as on an API error, what went wrong is in a box like that
  in the color of errors, instead of a frame of line characters.
- Icons beside the text say who is talking, instead of names above it.
- Tool calls, thoughts and plans step back, so the replies stand out.
- Color in the activity means something: running or failed.
- A one-line header: agent, model, mode, project, context used and status. Click
  the model or the mode to change it. What does not fit is left out.
- Code blocks get syntax colors in more languages, like `bash`, and those that
  only have a tree-sitter mode, like Go or TypeScript.
- Previous responses fold to one line, with the start of the last message and the
  number of tool calls.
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

## Folding

Click the icon beside a response to fold it, and again to unfold it. Your prompts
stay in view. With the keyboard:

| Command | |
| :-- | :-- |
| `agent-shell-studio-toggle-response` | fold the response at point, or unfold it |
| `agent-shell-studio-toggle-all-responses` | fold all responses but the latest, or unfold them |

`RET` also unfolds a folded line. The latest response always stays open. A search
opens the responses it finds something in, and folds them again when it ends
elsewhere.

The commands have no keys of their own; to add some:

```elisp
(keymap-set agent-shell-mode-map "C-c f" #'agent-shell-studio-toggle-response)
(keymap-set agent-shell-mode-map "C-c F" #'agent-shell-studio-toggle-all-responses)
```

Set `agent-shell-studio-auto-fold` to fold each response when you send the next
prompt. Tool calls drawn before the mode was turned on are not counted.

The icons, boxes and folding need `agent-shell-chat-mode`, which is on by default.
The icons are in the left margin, so a package that also uses it, for example to
center text, may move them.

## Configuration

| Option | Default | |
| :-- | :-- | :-- |
| `agent-shell-studio-header` | `t` | use the one-line header |
| `agent-shell-studio-languages` | | mode that colors each language, like `sh` for `bash` |
| `agent-shell-studio-highlight-line` | `nil` | keep `global-hl-line-mode` in conversations |
| `agent-shell-studio-line-spacing` | `nil` | extra space between lines; leaves gaps in table borders |
| `agent-shell-studio-auto-fold` | `nil` | fold a response when you send the next prompt |
| `agent-shell-studio-tool-icons` | | icon of each kind of tool call |

Set them before turning the mode on, or turn it off and on again. The faces are
in `M-x customize-group RET agent-shell-studio`; `agent-shell-studio-prompt` is the
box around prompts, and `agent-shell-studio-prompt-bar` its bar;
errors have `agent-shell-studio-error` and `agent-shell-studio-error-bar`.

While the mode is on, it sets `agent-shell-chat-label-function`,
`agent-shell-status-kind-label-function` and `agent-shell-header-style`.

## Development

`make` compiles the package and runs the tests. They use real agent-shell
sessions, with `test/fake-agent.py` in place of an agent (needs `python3`).

The header, prompts and folding rely on internals of agent-shell, which an update may
change; the tests check for them.
