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
| Vol | | Master volume |
| Pace | | Speed of chord changes and glides (0.5x to 2x), from the next chord |
| | H | Hide or show the bar (it also fades out on its own when idle) |
| | F | Toggle fullscreen |

## Files

- `scripts/liminal.gd`: harmony, voice leading, synthesis and drawing.
  Inspector options: voice count, fixed seed, chord and glide timing,
  scroll speed, title and subtitle.
- `scripts/ui.gd`: the control bar, built and styled in code.
- `main.tscn`: a Node2D (liminal.gd) with a CanvasLayer child (ui.gd).

## How it works

1. Every few seconds a new chord is picked from `CHORDS` in liminal.gd.
2. The bass moves to the chord's root. The other voices each move to the
   nearest chord tone, never crossing, with the least total movement.
3. Each voice glides there at its own moment, with an ease-in-out curve in
   pitch space.
4. Pitch becomes frequency through f(n) = 440 * 2^((n - 69) / 12), and plays as
   soft sine tones through a large reverb.

## Exporting

To use Godot's export templates, go to Project, then Export. In a web
build, the browser keeps audio silent until the first click or key press.
