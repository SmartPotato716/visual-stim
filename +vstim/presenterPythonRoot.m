function root = presenterPythonRoot
%PRESENTERPYTHONROOT Folder that contains the vstim_present Python package.

root = string(fullfile(fileparts(fileparts(mfilename('fullpath'))), 'python'));
end
