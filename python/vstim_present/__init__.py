"""PsychoPy presentation back end for the visual-stim MATLAB package.

MATLAB owns the configuration, the stimulus sequence and all stimulus
geometry. It writes a pixel-space "render plan"; this package opens the
stimulus display, draws that plan frame by frame, drives the Arduino TTL
line and reports every flip timestamp back to MATLAB.

Nothing here decides *what* to show. Keeping all geometry in MATLAB means the
saved runData, the analysis code and the GUI settings are unchanged by the
move from Psychtoolbox to PsychoPy.
"""

PROTOCOL_VERSION = 1
