function plan = buildfile
%BUILDFILE  Tasks for buildtool.
%   buildtool check      Code Analyzer on toolbox/ (fails on errors)
%   buildtool test       host tests (tests/O1Tests.m, tag "host"); with O1_BOARD=1 also the board tests
%   buildtool doc        info.xml, Help-browser contents, CITATION.cff, Getting Started page, search database
%   buildtool package    release/<name>-<version>.mltbx (runs check and doc first)
%   The package name is the first heading of README.md; version and identifier are in packageInfo below.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

import matlab.buildtool.tasks.CodeIssuesTask
import matlab.buildtool.tasks.TestTask

plan = buildplan(localfunctions);
plan("check") = CodeIssuesTask("toolbox", Description="Identify code issues in toolbox/");
if strcmp(getenv("O1_BOARD"), "1")
    plan("test") = TestTask("tests/O1Tests.m", Description="Run the host and board tests");
else
    plan("test") = TestTask("tests/O1Tests.m", Tag="host", Description="Run the host tests (O1_BOARD=1 adds the board tests)");
end
plan("package").Dependencies = ["check", "doc"];
plan.DefaultTasks = ["check", "test"];
end

function docTask(context)
% Write info.xml, the Help-browser contents title, CITATION.cff, Contents.m and the Getting Started page; build the search database
root = context.Plan.RootFolder;
m = packageInfo(root);
html = fullfile(root, "toolbox", "doc", "html");

% info.xml sits in toolbox/ (on the MATLAB path) and points to the HTML pages
info = join([
    "<?xml version=""1.0"" encoding=""utf-8""?>"
    "<!-- Written by buildtool doc; the name is the first heading of README.md. -->"
    "<productinfo>"
    "    <matlabrelease>R2026b</matlabrelease>"
    "    <name>" + xmlText(m.title) + "</name>"
    "    <type>links_targets</type>"
    "    <icon></icon>"
    "    <help_location>doc/html</help_location>"
    "    <help_contents_icon></help_contents_icon>"
    "</productinfo>"
    ""], newline);
writeText(fullfile(root, "toolbox", "info.xml"), info);

tocFile = fullfile(html, "helptoc.xml");
writeText(tocFile, regexprep(fileread(tocFile), '(<tocitem target="index.html">)[^<\n]*', "$1" + xmlText(m.title), "once"));

cff = fullfile(root, "CITATION.cff");
txt = regexprep(fileread(cff), '^title: .*$', "title: """ + m.title + """", "once", "lineanchors", "dotexceptnewline");
writeText(cff, regexprep(txt, '^version: .*$', "version: " + m.version, "once", "lineanchors", "dotexceptnewline"));

contents = fullfile(root, "toolbox", "Contents.m");
txt = regexprep(fileread(contents), '^% Version .*$', "% Version " + m.version + " (R2026b)", "once", ...
                "lineanchors", "dotexceptnewline");
writeText(contents, regexprep(txt, '^% [^\n]*', "% " + m.title, "once"));

% Getting Started: the live script (plain-text .m format) as an HTML page for the Help browser, not run
export(fullfile(root, "toolbox", "doc", "GettingStarted.m"), fullfile(html, "getting_started.html"));

% builddocsearchdb accepts only help locations of a toolbox whose info.xml is on the path
addpath(fullfile(root, "toolbox"));
restore = onCleanup(@() rmpath(fullfile(root, "toolbox")));
builddocsearchdb(html);
fprintf("help pages for ""%s"" in %s\n", m.title, html);
end

function packageTask(context)
% Package the toolbox as release/<name>-<version>.mltbx
root = context.Plan.RootFolder;
m = packageInfo(root);
tbx = fullfile(root, "toolbox");
out = fullfile(root, "release");
if ~isfolder(out)
    mkdir(out);
end

opts = matlab.addons.toolbox.ToolboxOptions(root, m.id);
opts.ToolboxName = m.title;
opts.ToolboxVersion = m.version;
opts.Summary = "Embedded Coder target and 24 Simulink blocks for the T3 Gemstone O1 board (TI AM67A): real-time " + ...
               "Linux, external mode, PIL and TIDL inference.";
opts.Description = "Simulink blocks and an Embedded Coder target for the T3 Gemstone O1 (Texas Instruments AM67A, " + ...
    "four Arm Cortex-A53 cores, two C7x/MMA deep-learning accelerators, Ubuntu 22.04). Models are built on the " + ...
    "board over SSH with its own CMake and gcc, run in real time under the PREEMPT_RT kernel, and can be tuned " + ...
    "from Simulink in external mode (XCP on TCP/IP). Also: processor-in-the-loop with execution-time profiling, " + ...
    "MATLAB functions as programs on the board (o1_codegen), board tools, and blocks for the on-board IMU and " + ...
    "barometer, GPIO, PWM with a safe stop, TIDL inference, UDP, MQTT, serial, I2C, SPI, CAN, ALSA audio, V4L2 " + ...
    "cameras and video display and streaming.";
opts.AuthorName = "Bahaeddin Türkoğlu";
opts.AuthorCompany = "Ankara University";
opts.ToolboxImageFile = fullfile(root, "docs", "images", "toolbox_icon.png");
opts.ToolboxFiles = [fullfile(root, ["README.md", "LICENSE", "THIRD_PARTY_NOTICES.md", "CHANGELOG.md"]), ...
                     fullfile(root, "board", "61-o1-pwm.rules"), toolboxFiles(tbx)];
ex = dir(fullfile(tbx, "examples"));
ex = ex([ex.isdir] & ~startsWith({ex.name}, "."));
opts.ToolboxMatlabPath = [tbx, fullfile(tbx, "examples"), string(fullfile({ex.folder}, {ex.name}))];   % examples open by name
opts.ToolboxGettingStartedGuide = fullfile(tbx, "doc", "GettingStarted.m");
opts.Readme = fullfile(root, "README.md");
opts.MinimumMatlabRelease = "R2026b";
opts.MaximumMatlabRelease = "";
opts.SupportedPlatforms = struct("Win64", false, "Glnxa64", false, "Mac", true, "MatlabOnline", false);
bt = warning("off", "backtrace");   % in -batch mode MATLAB warns that it cannot validate product names
restoreBt = onCleanup(@() warning(bt));
opts.ProductDependencies = ["Simulink", "Embedded Coder", "Simulink Coder", "MATLAB Coder"];
clear restoreBt
opts.OutputFile = fullfile(out, m.file);
matlab.addons.toolbox.packageToolbox(opts);
fprintf("wrote %s (%d files)\n", opts.OutputFile, numel(opts.ToolboxFiles));
end

function m = packageInfo(root)
% Name, version, identifier and file name of the package. The name is the first heading of README.md.
readme = readlines(fullfile(root, "README.md"), EmptyLineRule="skip");
m.title = strip(erase(extractAfter(readme(1), "# "), {char(174), char(8482)}));   % without (R) and (TM)
m.version = "0.1.0";
m.id = "8e90b689-7525-46fa-afc2-042bdbc53bb3";   % add-on identifier; keep it for every version
m.file = regexprep(m.title, "[^A-Za-z0-9]+", "_") + "-" + m.version + ".mltbx";
end

function f = toolboxFiles(tbx)
% Files under toolbox/ without build output and editor backups
d = dir(fullfile(tbx, "**", "*"));
d = d(~[d.isdir]);
f = string(fullfile({d.folder}, {d.name}));
skip = contains(f, [filesep + "slprj" + filesep, "_ert_rtw" + filesep]) | ...
       endsWith(f, [".slxc", ".asv", ".autosave", ".DS_Store", "custom_toolbox.json"]);   % the last holds local paths
f = f(~skip);
end

function s = xmlText(s)
s = replace(s, ["&", "<", ">"], ["&amp;", "&lt;", "&gt;"]);
end

function writeText(file, txt)
fid = fopen(file, "w", "n", "UTF-8");
assert(fid > 0, "cannot write %s", file);
fprintf(fid, "%s", txt);
fclose(fid);
end
