# The 🇮🇳 Zenda

A macOS menu bar app that shows a flag of the India. It waves and the movement follows memory, CPU and GPU usage.

![The flag window](docs/flag.png)

## Install

macOS 14 or later. Needs `swiftc` from the Xcode command line tools (`xcode-select --install`) and [just](https://github.com/casey/just).

```sh
git clone https://github.com/lonkar-org/the-zenda.git
cd the-zenda
just install    # builds, signs ad hoc, copies to ~/Applications and starts it
```

`just uninstall` removes it. Turn Open at Login off in the menu first or macOS keeps a dead row in Login Items.

## Use

| Action       | Result                                               |
| ------------ | ---------------------------------------------------- |
| Click        | the menu                                             |
| Double-click | the flag in a 3:2 window, simulated as cloth in wind |
| Right-click  | the menu, without the wait for a second click        |
| ⌘-drag       | moves it along the menu bar                          |

Wave Speed and Ripples are set on their own in the menu.

| Setting  | Choices                                                                       | Default                                            |
| -------- | ----------------------------------------------------------------------------- | -------------------------------------------------- |
| Follows  | CPU, GPU, CPU and GPU combined, memory, the higher of CPU and memory, nothing | memory for speed, CPU and GPU combined for ripples |
| Responds | directly or inversely                                                         | directly                                           |

With Reduce Motion on in System Settings the flag doesn't move.

## The flag

Both flags are drawn from [IS 1:1968](https://law.resource.org/pub/in/bis/S12/is.1.1968.pdf), the Bureau of Indian Standards specification for the national flag, with its four amendments. The figures are in [Sources/FlagSpec.swift](Sources/FlagSpec.swift).

| Part          | From the standard                                         | Here      |
| ------------- | --------------------------------------------------------- | --------- |
| Shape         | 3:2, three equal bands                                    | same      |
| Ashoka Chakra | 740 mm across on a flag 2400 mm high, 24 spokes, Figure 4 | same      |
| Saffron       | x 0.538, y 0.360, brightness 21.5%                        | `#F4663C` |
| White         | x 0.313, y 0.319, brightness 72.6%                        | `#FFFDFA` |
| Green         | x 0.288, y 0.395, brightness 8.9%                         | `#3C6C4D` |
| Navy blue     | no figures, a sealed sample                               | `#000080` |

The colours were measured under illuminant C. They're adapted to the screen's D65 with the flag's white taken as the screen's white.

## Develop

| Command             | What it does                                                         |
| ------------------- | -------------------------------------------------------------------- |
| `just run`          | builds and starts it from `dist/`                                    |
| `just test`         | self-test: load mapping, cloth, flag dimensions and colours          |
| `just preview`      | draws both flags to PNGs in `dist/`                                  |
| `just picture` | draws the picture above |
| `just check-window` | opens, closes and reopens the window and fails unless the flag moved |
| `just lint`         | shellcheck                                                           |

## License

Public domain, under the [Unlicense](LICENSE). No conditions, no fees and no credit needed.
