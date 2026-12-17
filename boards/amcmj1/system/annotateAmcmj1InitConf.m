% Copyright (C) 2026 Fondazione Istituto Italiano di Tecnologia (IIT)
% All Rights Reserved.

function annotateAmcmj1InitConf(modelName, buildFolder)
% Add field-name comments to the generated Amcmj1InitConf initializer.
if nargin < 2
    buildDirs = RTW.getBuildDir(modelName);
    buildFolder = buildDirs.BuildDirectory;
end

variableName = 'Amcmj1InitConf';
param = Simulink.data.evalinGlobal(modelName, variableName);
assert(isscalar(param.Value), 'This hook expects one actuator configuration.');
dictionary = Simulink.data.dictionary.open(get_param(modelName, 'DataDictionary'));
busName = strtrim(extractAfter(param.DataType, 'Bus:'));
layout = Simulink.Bus.createMATLABStruct(char(busName), [], 1, dictionary);

files = [dir(fullfile(buildFolder, '*.cpp')); dir(fullfile(buildFolder, '*.c'))];
expression = ['\<' variableName '\>\s*(?<array>\[[^\]\r\n]*\])?\s*=\s*(?=\{)'];
matches = struct('file', {}, 'code', {}, 'start', {}, 'isArray', {});
for file = files(:).'
    filePath = fullfile(file.folder, file.name);
    fileId = fopen(filePath, 'rb');
    assert(fileId >= 0, 'Cannot read %s.', filePath);
    code = char(fread(fileId, Inf, '*uint8').');
    fclose(fileId);
    [~, ending, captures] = regexp(code, expression, 'start', 'end', 'names', 'once');
    if ~isempty(ending)
        matches(end + 1) = struct('file', filePath, 'code', code, ...
            'start', ending + 1, 'isArray', ~isempty(captures.array)); %#ok<AGROW>
    end
end
assert(isscalar(matches), 'Expected one generated definition of %s in %s.', ...
    variableName, buildFolder);

match = matches(1);
[initializer, after] = readInitializer(match.code, match.start);
% Remove comments previously inserted by either version of this hook.
initializer = regexprep(initializer, '/\* Amcmj1InitConf\.[\w.]+ \*/ ', '');
rootFields = strjoin(fieldnames(layout), '|');
shortComment = [' /\* (?:' rootFields ')(?:\.\w+)* \*/'];
initializer = regexprep(initializer, shortComment, '');
if match.isArray
    starts = annotateValue(initializer, 1, {layout}, '', []);
else
    starts = annotateValue(initializer, 1, layout, '', []);
end

for index = numel(starts):-1:1
    entry = starts(index);
    initializer = [initializer(1:entry.position), ' /* ', entry.label, ...
        ' */', initializer(entry.position+1:end)];
end
updated = [match.code(1:match.start-1), initializer, match.code(after:end)];
replaceSource(match.file, updated);
end

function [initializer, after] = readInitializer(code, first)
% Find the closing brace while ignoring braces in comments and literals.
[positions, endings, tokens] = regexp(code(first:end), ...
    [lexicalNoise() '|[{}]'], 'start', 'end', 'match');
braces = strcmp(tokens, '{') | strcmp(tokens, '}');
positions = positions(braces);
endings = endings(braces);
depth = cumsum(2 * strcmp(tokens(braces), '{') - 1);
last = find(depth == 0, 1);
assert(~isempty(last) && positions(1) == 1, 'Incomplete C/C++ initializer.');
after = first + endings(last);
initializer = code(first:after-1);
end

function comments = annotateValue(text, offset, layout, label, comma)
comments = struct('position', {}, 'label', {});
if ~isstruct(layout) && ~iscell(layout)
    assert(isscalar(layout) && text(1) ~= '{' && text(1) ~= '.', ...
        'Unsupported initializer for %s.', label);
    position = offset + numel(text) - 1;
    if ~isempty(comma)
        position = comma;
    end
    comments = struct('position', position, 'label', label);
    return
end

assert(text(1) == '{' && text(end) == '}', 'Expected an aggregate for %s.', label);
[begins, ends, commas] = aggregateMembers(text);
if iscell(layout)
    assert(isscalar(begins), 'Expected one actuator in %s.', label);
    comments = annotateValue(text(begins:ends), offset + begins - 1, layout{1}, label, []);
    return
end
names = fieldnames(layout);
assert(numel(begins) == numel(names), 'Field count mismatch at offset %d (%s).', offset, label);
for index = 1:numel(names)
    field = names{index};
    fieldPath = field;
    if ~isempty(label)
        fieldPath = [label '.' field];
    end
    commaPosition = [];
    if commas(index) > 0
        commaPosition = offset + commas(index) - 1;
    end
    nested = annotateValue(text(begins(index):ends(index)), ...
        offset + begins(index) - 1, layout.(field), fieldPath, commaPosition);
    comments = [comments, nested]; %#ok<AGROW>
end
end

function [begins, ends, commas] = aggregateMembers(text)
[positions, tokens] = regexp(text, [lexicalNoise() '|[{},()]|\[|\]'], 'start', 'match');
opens = ismember(tokens, {'{', '(', '['});
closes = ismember(tokens, {'}', ')', ']'});
depth = cumsum(double(opens) - double(closes));
separators = [1, positions(depth == 1 & strcmp(tokens, ',')), numel(text)];
begins = [];
ends = [];
commas = [];
for index = 1:numel(separators)-1
    first = separators(index) + 1;
    member = text(first:separators(index+1)-1);
    prefix = regexp(member, ['^(?:\s|' lexicalNoise() ')*'], 'end', 'once', 'emptymatch');
    [commentStarts, commentEnds, lexemes] = regexp(member, lexicalNoise(), ...
        'start', 'end', 'match');
    realText = member;
    for token = find(startsWith(lexemes, '/'))
        realText(commentStarts(token):commentEnds(token)) = ' ';
    end
    last = find(~isspace(realText), 1, 'last');
    if ~isempty(last) && prefix < last
        begins(end + 1) = first + prefix; %#ok<AGROW>
        ends(end + 1) = first + last - 1; %#ok<AGROW>
        comma = separators(index + 1);
        if text(comma) ~= ','
            comma = 0;
        end
        commas(end + 1) = comma; %#ok<AGROW>
    end
end
end

function pattern = lexicalNoise()
pattern = '/\*[\s\S]*?\*/|//[^\r\n]*|"(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*''';
end

function replaceSource(filePath, code)
temporaryFile = tempname(fileparts(filePath));
fileId = fopen(temporaryFile, 'wb');
assert(fileId >= 0, 'Cannot write %s.', temporaryFile);
count = fwrite(fileId, uint8(code), 'uint8');
status = fclose(fileId);
if count ~= numel(code) || status ~= 0
    delete(temporaryFile);
    error('Unable to write the annotated source.');
end
[ok, message] = movefile(temporaryFile, filePath, 'f');
if ~ok
    delete(temporaryFile);
    error('%s', message);
end
end
