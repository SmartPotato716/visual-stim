%% Open both movies in the workspace.
% Resolve paths relative to this script so it can run from any folder.
movieFolder = fileparts(mfilename('fullpath'));
woodsPath = fullfile(movieFolder, 'POV-in_the_woods.webm');
doverBoysPath = fullfile(movieFolder, ...
    'The_Dover_Boys_at_Pimento_University_1080p.webm');

assert(isfile(woodsPath), 'Movie file not found: %s', woodsPath);
assert(isfile(doverBoysPath), 'Movie file not found: %s', doverBoysPath);

% VideoReader keeps the movies available without decoding every frame into RAM.
% Reading WebM requires a codec supported by your MATLAB installation.
woodsMovie = VideoReader(woodsPath);
doverBoysMovie = VideoReader(doverBoysPath);

% Examples: read the next RGB frame, or reset playback to the beginning.
% woodsFrame = readFrame(woodsMovie);
% doverBoysFrame = readFrame(doverBoysMovie);
% woodsMovie.CurrentTime = 0;
% doverBoysMovie.CurrentTime = 0;
