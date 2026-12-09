# Adaptive visual stimulation

Readable MATLAB tools for receptive-field mapping during in vivo whole-cell
recordings. The MATLAB GUI, configurations, sequence generation, saved files
and analysis are unchanged; stimuli are drawn by
[PsychoPy](https://www.psychopy.org) in a separate Python process (see
[Presentation with PsychoPy](#presentation-with-psychopy)). The package provides six configurable protocols:

1. Bidirectional moving bars
2. Flashed bars
3. Locally sparse multi-tile noise
4. Fast Gabor tiling
5. Targeted Gabor grid
6. Classical/inverse/full-field Gabor stimuli

## First-time installation

Run:

```matlab
cd('C:\path\to\harnett_in_vivo_patch')  % use the actual package folder
installVisualStim
```

Install the [PsychoPy standalone release](https://www.psychopy.org/download.html)
first. The installer finds its `python.exe` (or asks for it; the environment
variable `VSTIM_PYTHON` overrides the choice), checks that PsychoPy, numpy and
pyserial import, lists the screens PsychoPy sees, and runs a short rendering
self-test (below). It then activates the bundled in-vivo-patch analysis
functions and configures the monitor, stimulus screen, display warping,
optional Arduino TTL output, and default output directory.
Settings are saved in the readable file `config/installation.json`.

Display geometry uses head-centered coordinates. The installer asks for the
straight-line eye-to-monitor-center distance, monitor-center horizontal offset
(positive toward animal-right), and vertical offset (positive upward). The
monitor is modeled as vertical and horizontally rotated so its face normal
points toward the animal. Azimuth/elevation center and visible monitor edges
are derived from those measurements. Automatically generated bar, tile, and
Gabor positions begin at the calculated monitor center and tile outward.

For sparse noise, `autoGridFromDisplay=true` makes `gridSize` a manual-only
setting. With the default `lockGridSpacingToTileSize=true`, changing
`tileSizeDeg` also changes grid spacing and the number of grid locations.
Tile dimensions and spacing are converted once at the monitor center and
remain constant in physical/pixel units over the entire display. Outermost
tiles may be clipped rather than resized.

`forceSquareTiles=true` is the default. The actual fullscreen resolution is
queried before sparse-sequence generation, and one shared pixel side length
is used for tile width, tile height, and (when locked) center spacing.

Optional display warping uses PsychoPy's `Warper`. Set `warpMode` in the
Display tab (or during `installVisualStim`) to `"none"` (default),
`"spherical"`, `"cylindrical"` or `"warpfile"` (with `warpFile`, a PsychoPy
warp file). `warpEyepoint` is the eye position in normalised screen
coordinates; empty derives it from the monitor's vertical offset.
Psychtoolbox geometry-calibration MAT files cannot be converted: saved
configurations that used one load with `warpMode =
"ptb_calibration_unsupported"`, and runs are refused until another warp mode
is chosen.

Fast Gabors drift by advancing spatial phase at `temporalFrequencyHz` while
holding contrast constant. Their Gaussian envelope remains stationary.

If MATLAB cannot persist its search path, run `setupVisualStim` at the start
of future MATLAB sessions.

## Windows and MATLAB R2023b

Both GUIs support 64-bit Windows with MATLAB R2023b. On each Windows
acquisition computer:

1. Install the PsychoPy standalone release (it includes Python, numpy,
   pyglet and pyserial).
2. Keep the package's bundled `vendor/in_vivo_patch` folder intact.
3. Connect the Arduino and note its `COM` port in Windows Device Manager.
4. Run `installVisualStim` on that machine rather than copying an installation
   configuration from macOS.
5. Run `checkVisualStimCompatibility` before the first experiment.

Saved installation and stimulus-GUI configurations are tagged by platform so
Unix paths and serial ports are not silently autoloaded on Windows. Cell
analysis sessions are portable: when moved, their runData and H5 pointers are
rebased to files beside the session MAT file. The analysis loader prefers the
normal WaveSurfer Windows scaling MEX and automatically falls back to readable
MATLAB scaling if that MEX is unavailable.

## Start the GUI

In MATLAB:

```matlab
cd('C:\path\to\harnett_in_vivo_patch')  % use the actual package folder
VisualStimGUI
```

The GUI edits a plain MATLAB configuration structure. Use **Preview sequence**
before a recording, then **Run stimulus** after WaveSurfer acquisition has
started.

## GUI configurations

All configuration files live under one hierarchy:

```text
config/
├── installation.json       machine, PsychoPy Python, monitor, and Arduino setup
└── gui/
    ├── default_config.json built-in-default descriptor
    └── *.mat               timestamped experiment configurations
```

**Save configuration** writes the current parameters for every stimulus
protocol, together with the shared display, TTL, session, and analysis settings,
to one file in `config/gui/`. Switching protocols retains each protocol's edits
for the rest of the GUI session. The newest saved configuration is loaded
automatically when the GUI starts, restoring the last active protocol and all
of the stored protocol parameters. **Load configuration** selects any saved
file manually. Older single-protocol configuration files remain supported.
Configurations saved for the Psychtoolbox version are converted on load:
Windows screen numbers move to PsychoPy numbering (Psychtoolbox screen 1 →
PsychoPy screen 0; Psychtoolbox screen 0, the whole desktop, becomes
automatic) and geometry-correction settings become `warpMode`.

## Synchronization contract

The TTL output is either an NI-DAQmx digital line (`sync.device = "nidaq"`,
e.g. a USB-6001's `sync.nidaqLine = "Dev1/port0/line0"`) or an Arduino
(`sync.device = "arduino"`, the default for older configurations), chosen in
`installVisualStim` or the GUI's **TTL output** tab. The NI line needs the
NI-DAQmx driver and the `nidaqmx` package in PsychoPy's Python:

```text
"C:\Program Files\PsychoPy\python.exe" -m pip install nidaqmx
```

The Arduino is treated as a stateless serial-to-TTL adapter:

- `a` sets the output high.
- `b` sets the output low.
- Every run explicitly starts low and ends low.
- Moving, flashed-bar, and Gabor trials use an epoch-high TTL.
- Sparse-noise patterns with no gray interval use a short onset pulse.
- Analysis does not assume that the first recorded edge is trial 1. If
  opening the Arduino serial port produces reset pulses, it selects the
  contiguous TTL block whose onset intervals and epoch durations best match
  the saved protocol, and reports how many leading/trailing edges it ignored.

WaveSurfer's recorded `Screen` digital input is the authoritative clock for
aligning stimuli to electrophysiology. PsychoPy flip timestamps and the
complete generated sequence are also saved for reconstruction and diagnostics.

Classical and inverse stimuli share one alpha aperture (the same smoothstep
edge the Psychtoolbox version used).
`diameterDeg` controls the classical patch and `inverseDiameterDeg` controls
the inverse gray region independently. For the inverse stimulus,
`inverseDiameterDeg` is the completely gray core; `edgeBlurDeg` starts at
that boundary and fades outward. Thus a 20-degree inverse diameter always
contains a solid 20-degree gray circle.

Flashed-bar and Gabor protocols take `interStimulusSec` as a
`[minimum maximum]` range in seconds (default `[0.45 0.55]`). Equal values,
e.g. `[1 1]`, give a fixed gray interval. Unequal values draw each trial's
interval uniformly from that range, reproducibly from `randomSeed`; the
drawn values are saved per trial in `sequence.trials.interStimulusSec`, and
the duration estimate uses the range's mean.

Gray intervals are whole display refreshes: `interStimulusSec` is rounded
to the nearest multiple of the frame interval. Grating protocols (Gabors and
inverse stimuli) require `backgroundGray = 0.5`.

## Saved files

Each completed or interrupted run saves a MAT file containing `runData`:

```text
runData.params       complete GUI configuration
runData.sequence     exact planned sequence
runData.presentation actual flip and TTL timestamps
runData.sync         TTL mode and serial settings
runData.status       completion and abort information
```

The output directory and optional WaveSurfer sweep label are set in the GUI.
For automatic WaveSurfer association, the Session tab stores a parent
directory (`D:\ephys\btsp` by default on Windows). Each run searches only the
current local date subfolder in `yyyyMMdd` format, for example
`D:\ephys\btsp\20260803`.
When a recent H5 is detected, that dated WaveSurfer folder becomes the output
directory for that stimulus run; otherwise the configured output directory is
used as the fallback. Run filenames include the detected WaveSurfer basename
when available and always include the stimulus protocol, for example
`cell_001_fast_gabor_tiling_visual_stim_20260803_143015.mat`.

## Quick receptive-field analysis

Start the separate analysis application with:

```matlab
VisualAnalysisGUI
```

Select the saved stimulus `runData` MAT file first. If its metadata points to
an existing WaveSurfer H5, the GUI shows that match and asks whether to use it
or choose a different H5. A missing or moved H5 can always be selected
manually.

The quick analysis uses the copied laboratory `loadws` followed by
`vstim.preprocessForAnalysis`. This RF-only path retains the standard voltage
low-pass filter, sharp-negative-artifact cleanup, drift adjustment, and
vendored spike detection/removal. It does not load a crop table, validate or
exclude datasets, filter plateaus/PSPs, extract plateaus, or calculate Vm
summary statistics. The vendored helpers and MATLAB/MEX loading dependencies
are stored under `vendor/in_vivo_patch/`; the original repository is not
required at runtime. Detected spikes are the only response source in this
version; spike-removed Vm is reserved as a future fallback.

Moving-bar runs save the actual flip time and center value of every displayed
frame. Analysis anchors each sweep to its recorded Screen TTL onset and maps
within-sweep spike times through those saved flip times; inter-TTL spacing is
not a spatial coordinate. Older files without per-frame flip times use
`(frame index - 1) * frame interval`, preferring the measured display IFI and
then the nominal frame rate. Results report when this nominal fallback was
used.

Implemented quick analyses are moving bars, flashed bars, sparse noise, fast
Gabor tiling, and targeted Gabor grids. Fast and targeted Gabor responses are
pooled across orientation at each location—orientation preference is not
estimated. Classical/inverse/full-field stimuli are intentionally left for
offline analysis.

Results include a spike RF center, Gaussian widths, bootstrap 95% confidence
interval and ellipse, split-half reliability, fit quality, TTL-match
diagnostics, and an edge warning. Results are saved alongside the stimulus run
by default and retain pointers to both the runData MAT and selected H5.

The analysis GUI is an accumulating cell workspace. Add and analyze one run,
return after the next stimulus protocol, and add the next run without losing
the earlier results. **Save session** stores the run/H5 pairings and completed
analyses so the cell can be reopened and extended later.

Use the protocol selector to page between moving-bar, flashed-bar,
sparse-noise, and Gabor mapping runs. Every run has its own editable
**Analysis parameters** page. Flashed-bar and Gabor baseline/response windows
start from the settings saved with that stimulus run and are constrained to
its actual stimulus/blank timing so the defaults do not enter an adjacent
trial. Moving-bar latency settings and sparse-noise lag, bin, regularization,
and cross-validation settings are exposed in the same editor. Editing a
parameter invalidates only that run's previous result.

The **Data metrics** page reports stimulus timing before analysis. After
analysis it also reports recording duration, sampling rate, spike count and
rate, TTL matching, spike-detector thresholds, spike-removed Vm statistics,
baseline/response/evoked firing rates where those windows apply, and the
selected peak-response lag for moving bars and sparse noise.

RF centers pass explicit response-quality gates before they are labeled
usable. Flat maps, insufficient peak response, insufficient spatial dynamic
range, or poor fits withhold the center and confidence interval. These
thresholds are editable per run. Previously saved analysis results that
predate these gates are invalidated when the cell session is loaded and must
be reanalyzed.

The selected-run display has two views, toggled at the top of the plot pane:

- **Response / RF** shows the raw response structure behind the fitted
  estimate. For moving bars: a spike-position raster and smoothed
  position PSTH per sweep direction, with the fitted center/ellipse marked
  in one of three styles - solid green (clean interior fit), dashed amber
  (usable but pinned to the edge of the tested range - a case the quality
  gates alone do not flag), or solid olive (not usable) - so a
  low-confidence estimate is never shown as equally trustworthy as a clean
  one. For fast Gabor tiling: a spatial grid of onset-aligned PSTHs, one
  per tested position (orientation pooled), with the same three-tier style
  outlining only the single tile nearest the fitted center - the
  continuous fitted center/ellipse itself is left to the cell consensus
  panel, so this view isn't crowded by a second copy of it. Other
  protocols keep the original scatter/profile plot.
- **Vm / Trials** is a generic acquisition-QC view for any protocol: a
  decimated whole-recording overview (spikes, drift, artifacts at a
  glance) and a compact single-trial viewer with Prev/Next, a trial
  number, and a condition filter - not a stack of every trial - for
  deciding whether a cell is worth continuing before the RF fit finishes.

Both views are computed once, alongside the RF fit, when a run is analyzed,
and render from that cached result afterward - switching views or reloading
a saved session never re-reads the WaveSurfer H5.

After at least two usable runs have been analyzed, **Generate consensus RF**
first combines repeat recordings within their mapping-protocol family and then
combines the protocol-family estimates. Both stages use bootstrap center
covariance for weighting. If component centers disagree more than their
uncertainties predict, the consensus covariance is inflated and the
disagreement is reported. Fast and targeted Gabor maps belong to one Gabor
mapping family; moving bars, flashed bars, and sparse noise remain separate
families. The cross-protocol stage also caps extreme precision and robustly
downweights a family that is separated from several agreeing methods; its
weight and a warning are saved with the consensus result.

## Simulated analysis session

`test_data/simulated_rf/` contains five paired WaveSurfer-style H5 and
`runData` MAT files representing one synthetic cell with a known RF center at
azimuth +5 degrees and elevation -5 degrees. It includes moving bars, flashed
bars, sparse noise, fast Gabor tiling, and a targeted Gabor grid. Every
recording is 72 seconds or shorter.

Run `tests/generateSimulatedAnalysisDatasets` to recreate the files and
`tests/validateSimulatedAnalysisDatasets` to exercise H5 loading,
preprocessing, TTL alignment, and RF recovery end to end.

## Code layout

- `VisualStimGUI.m` — programmatic GUI
- `VisualAnalysisGUI.m` — runData-first spike RF analysis GUI
- `+vstim/defaultConfig.m` — all defaults
- `+vstim/generateSequence.m` — protocol dispatcher
- `+vstim/generate*.m` — readable sequence generators
- `+vstim/runProtocol.m` — starts the presenter, hands it the plan, saves
  `runData` and runs presentation QC
- `+vstim/buildRenderPlan.m` — per-trial pixel geometry for the presenter
  (what the former `drawStimulus.m` computed each frame)
- `+vstim/PresenterProcess.m` — the Python child process and its JSON messages
- `python/vstim_present/` — the PsychoPy presenter: frame loop, drawing,
  Arduino TTL (pyserial), rendering self-test, and a simulated back end for
  tests
- `+vstim/buildTrialInspection.m` — generic Vm/trial QC data for any protocol
- `+vstim/analyzeMovingBarInspection.m`, `+vstim/analyzeGaborMapInspection.m`
  — raster/PSTH and spatial-PSTH evidence behind the moving-bar/Gabor RF fit
- `+vstim/rfOverlayStyle.m` — shared three-tier usable/edge/unusable styling
- `+vstim/loadRun.m` — saved-run loader
- `+vstim/emptyAnalysisResult.m` — common offline-result schema
- `vendor/in_vivo_patch/` — unchanged copied WaveSurfer loading and standard
  preprocessing functions, including platform-specific scaling MEX files

The sequence generators and analysis do not require PsychoPy and can be run
on an analysis computer. `tests/runPresentationTests` runs every protocol
end to end against the simulated presenter (no display needed); the Python
unit tests run with `python -m unittest discover -s tests` in `python/`.

## Presentation with PsychoPy

Psychtoolbox was replaced by PsychoPy for licensing reasons. MATLAB still owns
the GUI, configurations, sequence generation and saved `runData`; for each run
it starts `python -m vstim_present present` with PsychoPy's Python and talks to
it over stdin/stdout:

1. Python opens the fullscreen window on the configured screen, measures the
   refresh rate, and reports it (`ready`).
2. MATLAB generates the sequence for that refresh rate, converts it to a pixel
   render plan (`buildRenderPlan`), and sends it (`go`).
3. Python presents it, raises and lowers the Arduino TTL around each
   stimulus, reports progress, and writes the flip timestamps to a result
   file (`done`). MATLAB merges them into the same `runData.presentation`
   table as before.

The end of the presenter's stderr (PsychoPy warnings, tracebacks) is saved
in `runData.display.presenterLog` and attached to errors.

**Rendering self-test.** `installVisualStim` draws reference rectangles and
gratings off-screen and compares their pixels with the formulas the
Psychtoolbox version used, which also measures PsychoPy's grating-phase
convention (and hence drift direction) on that computer. Grating protocols
refuse to run until the self-test has passed; bars and sparse noise do not
need it. Repeat it with `installVisualStim` after updating PsychoPy or the
graphics driver.

**Cancelling.** **Cancel run** in the GUI sends a cancel command; the
presenter stops after the current refresh, forces the TTL low, closes its
window, and MATLAB saves the partial run as aborted. Escape in the stimulus
window does the same. If MATLAB stops talking to the presenter (its stdin
closes), the presenter also stops with the TTL low. The GUI must remain
visible on a display that is not covered by the fullscreen stimulus.

Every saved run includes `runData.display.presentationQuality`, with a
`PASS`, `WARN`, or `INCOMPLETE` verdict based on expected versus presented
frames, missed refreshes, long frame intervals, estimated
dropped refreshes, and inter-stimulus timing. Recalculate or inspect it with:

```matlab
saved = load('visual_stim_...mat');
quality = vstim.assessPresentationQuality(saved.runData)
```

This report verifies software scheduling and flip timestamps. A photodiode
recorded by WaveSurfer is still required to independently verify the physical
monitor's luminance transitions.
