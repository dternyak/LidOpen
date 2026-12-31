# LidOpen

A tile on your Mac's desktop that keeps the Mac running with the lid shut. Click it to turn that on, click again to go back to normal.

![Every state of the tile](docs/states.png)

## Install

You need macOS 14 or later and Xcode or its command line tools.

```sh
./build.sh
mkdir -p ~/Applications && cp -R LidOpen.app ~/Applications/
open ~/Applications/LidOpen.app
```

## How it works

`caffeinate` does not stop a MacBook sleeping when the lid closes. `sudo pmset -a disablesleep 1` does, and that is what LidOpen runs.

The first click asks for your password once. It adds a rule to `/etc/sudoers.d/` that lets your account run exactly two commands without a password: `pmset -a disablesleep 1` and `pmset -a disablesleep 0`. Any program running as you can then use those two commands too.

Normal sleep comes back when you:

- click the tile again
- quit the app
- drop below 20% on battery

While the battery is that low, the tile says **Battery low** and will not turn on until you plug in.

Keep the Mac somewhere ventilated while it is on, not in a bag.

## Remove it

Right-click the cup in the menu bar, untick **Always on Desktop**, choose **Remove One-Click Permission…**, then quit and delete the app.

## License

MIT
