# Liminal

Slowly drifting, voice-led chords, drawn as lines. Every sound is generated
in real time; there are no audio files.

## Run

Open Godot 4.3 or newer, choose **Import**, pick this folder's `project.godot`,
then press **Play** (F5).

## Controls

| Control | Key | What it does |
|---|---|---|
| Pause / Play | Space | Fades out and freezes, or resumes |
| New | N | Fades out and starts a new piece with a new seed |
| | B | Goes back to the previous piece |
| Next | → | Moves to a new chord now |
| | 1–8 | Moves to that chord of the current mood now (the Mood tooltip lists them) |
| Hold | ↓ | Stays on the current chord until pressed again; Next and 1–8 still work |
| Mood | M | Switches the chord set, roughly bright to dark: Lush, Warm, Sun, Hymn, Open, Float, Dream, Dusk, Frost, Noir, Dark. Shift+M goes back |
| Drift | D | Every 3, 10 or 30 minutes of playing, wanders to the mood just before or after this one. Hold pauses it |
| Rec | R | Records what you hear, reverb included; press again to save a WAV file to Downloads (a browser download on the web) |
| Sleep | Z | Fades out and pauses after 15, 30 or 60 minutes of playing |
| Seed | C | Shows the seed. Type one, or paste a shared code or link, and press Enter to play that piece. C copies this piece's code (see Sharing) |
| Vol | | Master volume |
| Space | | Size and amount of the reverb |
| Wave | W | The oscillator shape: Sine, Triangle, Saw, Square |
| Sine bass | Shift+W | Keeps the bass a pure sine whatever the wave, so the low end stays clean |
| Pluck | P | Notes strike and fade like a harp instead of gliding: each chord is strummed, and single notes ring out between chords. The lines fade with the notes |
| Tone | | Sine: from pure tones to a warmer, organ-like sound. Other waves: from dark and muffled to bright |
| Chorus | | Adds a slightly detuned copy of every voice, panned apart: from off to a wide, shimmering wash |
| Breath | | Each voice slowly swells and fades on its own, so held chords keep moving |
| Pace | | Speed of chord changes and glides (0.5x to 2x), from the next chord |
| Key | [ ] | Moves every mood to another key, 5 semitones down to 6 up; chord names follow |
| Bright | | Shifts the upper voices up or down by up to 5 semitones |
| Voices | | 3 to 12 voices; a new one splits off the top line, a removed one merges into the line below |
| Scroll | | How fast the lines move left; slower shows more history |
| Click a line | | Mutes that voice (the line turns pale); Shift+click or right-click solos it |
| | U | Unmutes every voice |
| | H | Hide or show the bar (it also fades out on its own when idle) |
| | F | Toggle fullscreen |

## Sharing

C copies a code for the piece as it sounds now: its seed, plus the mood, key,
wave, sine bass, pluck, tone, chorus, breath, space, pace, voices and brightness wherever they differ
from the defaults, for example `1A2B3C4D mood=Noir key=2 wave=Saw chorus=0.4`.
Paste it into the seed field and press Enter to play it. Settings the code
leaves out go back to their defaults, so it sounds as it did for whoever
shared it. A bare seed changes only the piece and keeps your settings. Volume
scroll, drift and sleep are never shared.

## Files

- `scripts/liminal.gd`: harmony, voice leading, synthesis and drawing.
  Inspector options: voice count, fixed seed, chord and glide timing,
  scroll speed, title and subtitle.
- `scripts/ui.gd`: the control bar, built and styled in code.
- `main.tscn`: a Node2D (liminal.gd) with a CanvasLayer child (ui.gd).

## How it works

1. Every few seconds a new chord is picked from the current mood's set in
   `MOODS` in liminal.gd.
2. The bass moves to the chord's root. The other voices each move to the
   nearest chord tone, never crossing, with the least total movement.
3. Each voice glides there at its own moment, with an ease-in-out curve in
   pitch space.
4. Pitch becomes frequency through f(n) = 440 * 2^((n - 69) / 12), and plays as
   tones of the chosen wave through a low-pass filter and a large reverb.

## Exporting

To use Godot's export templates, go to Project, then Export. In a web
build, the browser keeps audio silent until the first click or key press.
The page address always carries the current code
(`?seed=1A2B3C4D&mood=Noir&wave=Saw`), so a piece can be shared as a link,
and C copies that link.
