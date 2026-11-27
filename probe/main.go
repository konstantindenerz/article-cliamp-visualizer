// probe counts the kicks that 6-beat.lua finds. It mixes drum tracks with known
// hits, runs them through the spectrum analysis of cliamp and feeds the bands
// to the plugin. Both taps are models: the analysis is the one of v2.4.1, only
// the samples it gets differ.
//
//	go run . ../6-beat.lua               # the samples that are audible, what cliamp#738 aims for
//	go run . -tap latest ../6-beat.lua   # the blocks of the audio device, like v2.4.1 on macOS
//	go run . -wav a.wav -hits a.txt ../6-beat.lua   # your own track
//	go run . -dump ../6-beat.lua > bands.json       # every frame instead of the table
package main

import (
	"bufio"
	"encoding/binary"
	"encoding/json"
	"flag"
	"fmt"
	"math"
	"math/rand"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/bjarneo/cliamp/ui"
	lua "github.com/yuin/gopher-lua"
)

const (
	tick = 0.05 // seconds per frame
	warm = 4.0  // seconds at the start of a track that don't count
)

var sr = 44100.0 // sample rate, a wav brings its own

var (
	tap  = flag.String("tap", "audible", "audible or latest")
	wav  = flag.String("wav", "", "a 16-bit wav instead of the generated tracks")
	hits = flag.String("hits", "", "the hits of the wav, lines like: kick 1.234")
	dump = flag.Bool("dump", false, "print the bands of every frame as JSON instead of the table")
)

// peek is appended to the plugin. It reads whether the last frame was a kick.
const peek = `
function __kick() return since == 0 end
`

// host runs the plugin when the visualizer asks for a frame.
type host struct {
	L      *lua.LState
	plugin *lua.LTable
	kick   bool
	bands  [][]float64 // what the plugin got, frame by frame
}

func (h *host) InitVis(string, int, int) {}
func (h *host) DestroyVis(string)        {}

func (h *host) RenderVis(_ string, bands [ui.DefaultSpectrumBands]float64, rows, cols int, frame uint64) string {
	L := h.L
	levels := L.NewTable()
	for i, b := range bands {
		levels.RawSetInt(i+1, lua.LNumber(b))
	}
	h.bands = append(h.bands, bands[:])
	render := lua.P{Fn: h.plugin.RawGetString("render"), NRet: 1, Protect: true}
	check(L.CallByParam(render, h.plugin, levels, lua.LNumber(frame), lua.LNumber(rows), lua.LNumber(cols)))
	out := L.Get(-1).String()
	L.Pop(1)
	check(L.CallByParam(lua.P{Fn: L.GetGlobal("__kick"), NRet: 1, Protect: true}))
	h.kick = lua.LVAsBool(L.Get(-1))
	L.Pop(1)
	return out
}

func check(err error) {
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func load(path string) *host {
	src, err := os.ReadFile(path)
	check(err)
	h := &host{L: lua.NewState()}
	register := h.L.NewTable()
	register.RawSetString("register", h.L.NewFunction(func(L *lua.LState) int {
		h.plugin = L.NewTable()
		L.Push(h.plugin)
		return 1
	}))
	h.L.SetGlobal("plugin", register)
	check(h.L.DoString(string(src) + peek))
	return h
}

// play runs pcm through the analysis and the plugin, frame by frame. It
// returns the times of the kicks it found and the bands of every frame.
func play(path string, pcm []float64) (kicks []float64, bands [][]float64) {
	h := load(path)
	defer h.L.Close()
	v := ui.NewVisualizer(sr)
	v.Rows, v.Cols = 3, 20
	v.RegisterLuaVisualizers([]string{"probe"}, h)
	mode, _ := v.ModeByName("probe")
	v.SetMode(mode)
	base := time.Unix(1_700_000_000, 0)
	was := false
	for at := tick; at < float64(len(pcm))/sr; at += tick {
		end := int(at * sr)
		if *tap == "latest" {
			// The device takes an eighth of a second at a time, one to two
			// eighths ahead of the sound.
			end = min(len(pcm), int((math.Floor(at/0.125)+2)*0.125*sr))
		}
		start := max(0, end-2048)
		now := base.Add(time.Duration(at * float64(time.Second)))
		v.Tick(ui.VisTickContext{Now: now, Playing: true, Analyze: func(spec ui.VisAnalysisSpec) []float64 {
			return v.Analyze(pcm[start:end], spec)
		}})
		v.Render()
		if h.kick && !was {
			kicks = append(kicks, at)
		}
		was = h.kick
	}
	return kicks, h.bands
}

// track is a mix plus the times of its kicks and snares.
type track struct {
	name   string
	pcm    []float64
	kicks  []float64
	snares []float64
}

type hit struct {
	at   float64 // in beats
	gain float64
}

// build mixes a track of secs seconds from one-bar patterns (4 beats). sub
// turns the kick into an 808 that doubles as the bass, muffled low-passes the
// mix like lo-fi.
func build(name string, bpm, secs float64, kicks, snares, hats []hit, bass, pad float64, sub, muffled bool) track {
	rng := rand.New(rand.NewSource(1))
	n := int(secs * sr)
	pcm := make([]float64, n)
	beat := 60 / bpm
	t := track{name: name, pcm: pcm}
	add := func(at float64, length float64, f func(sec float64) float64) {
		start := int(at * sr)
		for i := 0; i < int(length*sr) && start+i < n; i++ {
			pcm[start+i] += f(float64(i) / sr)
		}
	}
	for bar := 0; bar < int(secs/(4*beat)); bar++ {
		origin := float64(bar) * 4 * beat
		for _, k := range kicks {
			at := origin + k.at*beat
			t.kicks = append(t.kicks, at)
			phase, tail := 0.0, 0.12
			if sub {
				tail = 0.45
			}
			add(at, tail*4, func(sec float64) float64 {
				// A sine that drops from 158 to 48 Hz, plus a click.
				phase += 2 * math.Pi * (48 + 110*math.Exp(-sec/0.03)) / sr
				click := 0.0
				if sec < 0.004 {
					click = 0.4 * (rng.Float64()*2 - 1)
				}
				return k.gain * (0.9*math.Sin(phase)*math.Exp(-sec/tail) + click)
			})
		}
		for _, s := range snares {
			at := origin + s.at*beat
			t.snares = append(t.snares, at)
			last := 0.0
			add(at, 0.35, func(sec float64) float64 {
				// A body at 190 Hz plus high-passed noise.
				white := rng.Float64()*2 - 1
				high := white - 0.85*last
				last = white
				return s.gain * (0.35*math.Sin(2*math.Pi*190*sec)*math.Exp(-sec/0.07) + 0.45*high*math.Exp(-sec/0.1))
			})
		}
		for _, hh := range hats {
			at := origin + hh.at*beat
			a, b := 0.0, 0.0
			add(at, 0.12, func(sec float64) float64 {
				// Noise differenced twice, which leaves only the top end.
				white := rng.Float64()*2 - 1
				d1 := white - a
				a = white
				d2 := d1 - b
				b = d1
				return hh.gain * 0.16 * d2 * math.Exp(-sec/0.025)
			})
		}
		root := []float64{55, 55, 65.4, 49}[bar%4]
		for q := 0; q < 8 && bass > 0; q++ {
			add(origin+float64(q)*beat/2+0.02, beat/2-0.03, func(sec float64) float64 {
				env := math.Min(1, sec/0.01) * math.Exp(-sec/0.25)
				return bass * env * (math.Sin(2*math.Pi*root*sec) + 0.4*math.Sin(2*math.Pi*2*root*sec) + 0.2*math.Sin(2*math.Pi*3*root*sec))
			})
		}
		if pad > 0 {
			add(origin, 4*beat, func(sec float64) float64 {
				sum := 0.0
				for _, f := range []float64{220, 277.2, 329.6, 440, 880, 1318} {
					sum += math.Sin(2 * math.Pi * f * sec)
				}
				return pad * sum * (0.8 + 0.2*math.Sin(2*math.Pi*0.3*sec))
			})
		}
	}
	if muffled {
		// Tape hiss, then two one-pole low-passes at 4 kHz.
		k := 1 - math.Exp(-2*math.Pi*4000/sr)
		a, b := 0.0, 0.0
		for i := range pcm {
			a += (pcm[i] + 0.02*(rng.Float64()*2-1) - a) * k
			b += (a - b) * k
			pcm[i] = b
		}
	}
	for i := range pcm {
		pcm[i] = math.Tanh(0.8 * pcm[i]) // stands in for a mastering limiter
	}
	return t
}

// tracks are the generated mixes. No tempo is a multiple of the 50 ms frame,
// otherwise every kick of a track would meet the same phase of it.
func tracks(secs float64) []track {
	four := []hit{{0, 1}, {1, 1}, {2, 1}, {3, 1}}
	backbeat := []hit{{1, 1}, {3, 1}}
	off8 := []hit{{0.5, 1}, {1.5, 1}, {2.5, 1}, {3.5, 1}}
	var all8, all16 []hit
	for i := range 8 {
		all8 = append(all8, hit{float64(i) / 2, 0.7 + 0.3*float64(i%2)})
	}
	for i := range 16 {
		all16 = append(all16, hit{float64(i) / 4, 0.5 + 0.5*float64((i+1)%2)})
	}
	return []track{
		build("house: 4 kicks, clap 2+4, offbeat hats", 128, secs, four, backbeat, off8, 0.25, 0.03, false, false),
		build("techno: 4 kicks, 16th hats, no snare", 138, secs, four, nil, all16, 0.3, 0.02, false, false),
		build("rock: kick 1+3, snare 2+4, 8th hats", 104, secs, []hit{{0, 1}, {2, 1}, {2.5, 0.8}}, backbeat, all8, 0.25, 0.04, false, false),
		build("dnb: break, 16th hats", 174, secs, []hit{{0, 1}, {2.5, 1}}, backbeat, all16, 0.3, 0.03, false, false),
		build("trap: 808 kicks, snare 3, hat rolls", 140, secs, []hit{{0, 1}, {1.5, 0.9}, {2.75, 0.9}}, []hit{{2, 1}}, all16, 0, 0.03, true, false),
		build("kick only", 122, secs, four, nil, nil, 0, 0, false, false),
		build("snare only", 122, secs, nil, backbeat, nil, 0, 0, false, false),
		build("hats only", 122, secs, nil, nil, all8, 0, 0, false, false),
		build("no drums: bass and pad", 122, secs, nil, nil, nil, 0.3, 0.05, false, false),
		build("lofi: muffled, soft drums, swung hats", 78, secs,
			[]hit{{0, 0.8}, {2, 0.7}, {2.75, 0.4}}, []hit{{1, 0.6}, {3, 0.6}},
			[]hit{{0, 0.5}, {0.62, 0.4}, {1, 0.5}, {1.62, 0.4}, {2, 0.5}, {2.62, 0.4}, {3, 0.5}, {3.62, 0.4}},
			0.3, 0.06, false, true),
	}
}

// match counts the true hits that were detected, the detections that belong
// to no hit, and the mean delay from hit to detection. Each tap gets a window
// of 190 ms around its usual delay, so none of them is rated more generously.
func match(truth, found []float64) (caught, extra int, late float64) {
	first, last := -0.03, 0.16
	if *tap == "latest" {
		first, last = -0.25, -0.06 // this tap runs ahead of the sound
	}
	used := make([]bool, len(found))
	for _, at := range truth {
		for i, f := range found {
			if !used[i] && f >= at+first && f <= at+last {
				used[i] = true
				caught++
				late += f - at
				break
			}
		}
	}
	for _, u := range used {
		if !u {
			extra++
		}
	}
	if caught > 0 {
		late /= float64(caught)
	}
	return
}

// recorded is a wav, mixed down to mono, with the kicks from a list of hits.
func recorded(path, list string) track {
	b, err := os.ReadFile(path)
	check(err)
	t := track{name: path}
	channels := 1
	for at := 12; at+8 <= len(b); {
		id, n := string(b[at:at+4]), int(binary.LittleEndian.Uint32(b[at+4:]))
		body := b[at+8 : min(len(b), at+8+n)]
		switch id {
		case "fmt ":
			channels = int(binary.LittleEndian.Uint16(body[2:]))
			sr = float64(binary.LittleEndian.Uint32(body[4:]))
			if bits := binary.LittleEndian.Uint16(body[14:]); bits != 16 {
				check(fmt.Errorf("%s has %d bits per sample, need 16", path, bits))
			}
		case "data":
			t.pcm = make([]float64, len(body)/(2*channels))
			for i := range t.pcm {
				for c := range channels {
					t.pcm[i] += float64(int16(binary.LittleEndian.Uint16(body[(i*channels+c)*2:]))) / 32768 / float64(channels)
				}
			}
		}
		at += 8 + n + n%2
	}
	f, err := os.Open(list)
	check(err)
	defer f.Close()
	for lines := bufio.NewScanner(f); lines.Scan(); {
		if kind, at, ok := strings.Cut(strings.TrimSpace(lines.Text()), " "); ok && kind == "kick" {
			sec, err := strconv.ParseFloat(strings.TrimSpace(at), 64)
			check(err)
			t.kicks = append(t.kicks, sec)
		}
	}
	sort.Float64s(t.kicks)
	return t
}

func after(xs []float64, sec float64) []float64 {
	return xs[sort.SearchFloat64s(xs, sec):]
}

// frames is what -dump prints for one track. Times are in seconds, frame i
// of bands ends at (i + 1) * tick.
type frames struct {
	Name   string      `json:"name"`
	Tap    string      `json:"tap"`
	Tick   float64     `json:"tick"`
	Kicks  []float64   `json:"kicks"`
	Snares []float64   `json:"snares"`
	Found  []float64   `json:"found"`
	Bands  [][]float64 `json:"bands"`
}

func main() {
	flag.Parse()
	if flag.NArg() != 1 {
		fmt.Fprintln(os.Stderr, "usage: probe [-tap audible|latest] [-dump] [-wav track.wav -hits track.txt] plugin.lua")
		os.Exit(2)
	}
	var list []track
	if *wav != "" {
		list = []track{recorded(*wav, *hits)}
	} else {
		list = tracks(60)
	}
	if *dump {
		var all []frames
		for _, t := range list {
			found, bands := play(flag.Arg(0), t.pcm)
			for _, frame := range bands {
				for i, b := range frame {
					frame[i] = math.Round(b*1e5) / 1e5
				}
			}
			all = append(all, frames{t.name, *tap, tick, t.kicks, t.snares, found, bands})
		}
		check(json.NewEncoder(os.Stdout).Encode(all))
		return
	}
	fmt.Printf("%-40s %6s %12s %6s %8s\n", "track", "kicks", "found", "false", "late")
	for _, t := range list {
		found, _ := play(flag.Arg(0), t.pcm)
		truth, found := after(t.kicks, warm), after(found, warm)
		caught, extra, late := match(truth, found)
		share := 0.0
		if len(truth) > 0 {
			share = 100 * float64(caught) / float64(len(truth))
		}
		fmt.Printf("%-40s %6d %5d (%3.0f%%) %6d %5.0f ms\n", t.name, len(truth), caught, share, extra, 1000*late)
	}
}
