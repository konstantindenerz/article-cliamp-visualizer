# article-cliamp-visualizer

Code for my blog post [Build the Gibson in Your Terminal](https://konstantin-denerz.com/build-the-gibson-in-your-terminal/), a small visualizer for [cliamp](https://github.com/bjarneo/cliamp) in six steps. Every file is a complete plugin.

```sh
mkdir -p ~/.config/cliamp/plugins
cp 6-beat.lua ~/.config/cliamp/plugins/mini-gibson.lua
cliamp plugins trust mini-gibson
```

Start cliamp, press `V` for full screen and then `v` until the line at the bottom says `Mode:Mini Gibson`. After an edit, trust the file again and restart cliamp.

Set `BACK` to the background of your terminal (from step 5 on). You need 24-bit color and a font with Braille characters. Tested with cliamp v2.5.0. Since that version cliamp hands a plugin the sound that plays ([bjarneo/cliamp#738](https://github.com/bjarneo/cliamp/pull/738)). With an older one the kicks in `6-beat.lua` flash early.

## Probe

`probe` counts the kicks `6-beat.lua` finds in generated drum tracks. It needs Go and downloads the rest itself.

```sh
cd probe
go run . ../6-beat.lua               # the samples that are audible, like cliamp since v2.5.0
go run . -tap latest ../6-beat.lua   # the blocks of the audio device, like v2.4.1 on macOS
```

Both are models on top of the spectrum analysis of v2.4.1. The code of #738 doesn't run here. A hit counts if it falls into a window of 190 ms around the usual delay of its tap.

With `-dump` it prints the bands of every frame as JSON instead of the table. The charts in the post are drawn from that.

For your own track, pass a 16-bit wav and a list of its kicks, one `kick 1.234` (seconds) per line:

```sh
go run . -wav track.wav -hits track.txt ../6-beat.lua
```

The full plugin: [cliamp-plugin-hack-the-gibson](https://github.com/konstantindenerz/cliamp-plugin-hack-the-gibson)

MIT
