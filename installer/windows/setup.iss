; RAVE's setup program for Windows, a script for Inno Setup 6.7. Stage setup of the build
; (steps/setup.py) compiles it and gives it, as /D<name>=<value>:
;   BuildId, RVersion, RMinor, PythonVersion, NodeVersion, PackageCount, Templates
;                facts of the build
;   Roots        the build's folder of the files to install
;   Documents    the folder with license.txt and readme.html (steps/setup.R)
;   Icon, Output the icon, and the folder the setup program goes to
;   LongestProgram  the characters of the longest path in the folder of the programs
; installer/windows/README.md ("The setup program") describes what an install, an update and
; an uninstall do. postinstall.py does what is left after the files are copied.
;
; A trial on a computer in use has folders and an id of its own: /DLocalAppData=, /DProgramData=,
; /DMenu= and /DId=, with LOCALAPPDATA, APPDATA and RAVE_ENVIRONMENT_KEY (see postinstall.py) set
; when the setup runs. installer/tests/windows/test_setup.py does so. /DCompression= is for a
; program that only a test installs (build.py --quick).

#ifndef Id
  #define Id "org.rave-ieeg.rave"
#endif
#ifndef LocalAppData
  #define LocalAppData "{localappdata}"
#endif
#ifndef ProgramData
  #define ProgramData "{commonappdata}"
#endif
#ifndef Menu
  #define Menu "{userprograms}"
#endif
#ifndef Compression
  #define Compression "lzma2/normal"
#endif

[Setup]
AppId={#Id}
AppName=RAVE
AppVersion={#BuildId}
AppVerName=RAVE {#BuildId}
AppPublisher=RAVE
AppPublisherURL=https://rave.wiki
UninstallDisplayName=RAVE
UninstallDisplayIcon={app}\current\rave-logo.ico
VersionInfoVersion={#BuildId}
; For one account, without an administrator
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; The first Windows on which R works in UTF-8
MinVersion=10.0.18362
DefaultDirName={code:ProgramsFolder}
DisableDirPage=yes
AlwaysShowDirOnReadyPage=yes
DisableProgramGroupPage=yes
DisableWelcomePage=no
; RaveRuns() looks for a RAVE that runs. Windows' own way would close R in the middle of its work.
CloseApplications=no
; RAVE's snippets are a folder link that the account made, which the programs started here follow
RedirectionGuard=no
ChangesEnvironment=yes
SetupMutex={#Id}.setup
SetupLogging=yes
; Python compares its .pyc files with the times of their sources
TimeStampsInUTC=yes
TimeStampRounding=0
Compression={#Compression}
SolidCompression=yes
LZMAUseSeparateProcess=yes
LZMANumBlockThreads=8
WizardStyle=modern
SetupIconFile={#Icon}
LicenseFile={#Documents}\license.txt
OutputDir={#Output}
OutputBaseFilename=RAVE-{#BuildId}-R{#RMinor}-x64

[Messages]
WelcomeLabel1=RAVE {#BuildId}
WelcomeLabel2=This installs RAVE for your account, ready to use without the internet:%n%n- R {#RVersion}. It is RAVE's own: an R that this computer has stays as it is.%n- RAVE's {#PackageCount} R packages, its pipelines, the template brain {#Templates}, and pandoc.%n- Python {#PythonVersion} and Node.js {#NodeVersion} for RAVE, unless you leave them out.%n%nA RAVE that this program installed before is replaced. Close it first. Your subject data, comments and profiles stay as they are.
SelectComponentsLabel2=RAVE uses Python for some of its pipelines, and Node.js for its AI agent tools and 3D viewer. To add one that you leave out now, run this program again.
; Below what PrepareToInstall() says
CannotContinue=Then click Back to try again, or Cancel to leave this program.
FinishedHeadingLabel=RAVE is installed
FinishedLabel=Open RAVE from the Start menu. It opens RAVE's launcher in your web browser, where you start and stop RAVE.%n%nIn a new Command Prompt or PowerShell window, the command rave does the same and more: rave --help lists what it can do.
ConfirmUninstall=Remove RAVE from your account?%n%nThis removes RAVE's programs, with the packages that were added to them, its pipelines, template brains, settings and caches.%n%nIt keeps your subject data, comments and logs (AppData\Local\RAVE) and your profiles (AppData\Roaming\RAVE).

[Types]
Name: "chosen"; Description: "RAVE"; Flags: iscustom

[Components]
Name: "rave"; Description: "RAVE {#BuildId} with R {#RVersion}"; Types: chosen; Flags: fixed
Name: "python"; Description: "Python {#PythonVersion} for RAVE"; Types: chosen
Name: "nodejs"; Description: "Node.js {#NodeVersion}"; Types: chosen

; BUILD comes last: a folder without it is a RAVE that is not complete
[Files]
Source: "{#Roots}\bin\*"; DestDir: "{app}\bin"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Roots}\python\*"; DestDir: "{app}\ExternBin\python"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Roots}\r\*"; DestDir: "{app}\ExternBin\R"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Roots}\pandoc\*"; DestDir: "{app}\ExternBin\pandoc"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Roots}\build\*"; Excludes: "\BUILD"; DestDir: "{app}\current"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Icon}"; DestDir: "{app}\current"; DestName: "rave-logo.ico"; Flags: ignoreversion
Source: "{#Documents}\license.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Documents}\readme.html"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Roots}\shared\*"; DestDir: "{#LocalAppData}\RAVE\UserPreferences\shared\data"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Roots}\nodejs\*"; DestDir: "{app}\ExternBin\nodejs"; Components: nodejs; Flags: ignoreversion recursesubdirs createallsubdirs solidbreak
Source: "{#Roots}\conda\*"; DestDir: "{app}\ExternBin\conda"; Components: python; Flags: ignoreversion recursesubdirs createallsubdirs solidbreak
Source: "{#Roots}\build\BUILD"; DestDir: "{app}\current"; Flags: ignoreversion solidbreak

[Icons]
Name: "{#Menu}\RAVE"; Filename: "{app}\bin\rave.exe"; Parameters: "launcher"; WorkingDir: "{%USERPROFILE}"; IconFilename: "{app}\current\rave-logo.ico"; Comment: "Opens RAVE's launcher in your web browser. Closing its window ends the launcher."

[Run]
Filename: "{app}\bin\rave.exe"; Parameters: "launcher"; WorkingDir: "{%USERPROFILE}"; Description: "Open RAVE"; Flags: postinstall nowait skipifsilent; Check: IsSetUp
Filename: "{app}\readme.html"; Description: "Read about RAVE's folders, updates and removal"; Flags: postinstall shellexec nowait skipifsilent unchecked; Check: IsSetUp

[UninstallRun]
Filename: "{app}\ExternBin\python\python.exe"; Parameters: """{app}\current\postinstall.py"" --uninstall ""{app}"""; Flags: runhidden; RunOnceId: "RAVE"

[UninstallDelete]
Type: filesandordirs; Name: "{app}"
Type: filesandordirs; Name: "{app}.old*"
Type: filesandordirs; Name: "{#LocalAppData}\RAVE\UserPreferences"

[Code]
var
  Programs: String;       // {app}, the folder of the programs
  Before: String;         // where the RAVE that was in it waits until this one is set up
  VersionBefore: String;
  LastLine: String;       // what postinstall.py printed last
  Problem: String;        // why RAVE could not be set up

{ An account's folder has a letter that conda cannot take, or is so long that paths in RAVE would
  pass the 259 characters that Windows' programs can use: RAVE goes to a folder of the account in
  ProgramData then (rave_install_roots() in R/system-helpers.R knows it too). }
function ProgramsFolder(Param: String): String;
var
  I: Integer;
  Fits: Boolean;
begin
  Result := ExpandConstant('{#LocalAppData}\Programs\RAVE');
  Fits := Length(Result) + 1 + {#LongestProgram} <= 259;
  for I := 1 to Length(Result) do
    Fits := Fits and (Ord(Result[I]) < 127);
  if not Fits then
    Result := ExpandConstant('{#ProgramData}\RAVE-') + Copy(GetMD5OfString(Utf8Encode(GetUserNameString)), 1, 8);
end;

{ What the page before the install lists: not the type of [Types], which is always the same }
function UpdateReadyMemo(Space, NewLine, UserInfo, Folder, Kind, Parts, Menu, Tasks: String): String;
begin
  Result := Folder + NewLine + NewLine + Parts;
end;

{ A program that runs, or a DLL that one uses: Windows opens neither for writing }
function InUse(FileName: String): Boolean;
begin
  Result := False;
  if FileExists(FileName) then
    try
      TFileStream.Create(FileName, fmOpenReadWrite or fmShareDenyNone).Free;
    except
      Result := True;
    end;
end;

function RaveRuns(Root: String): Boolean;
var
  Attempt: Integer;
begin
  { A virus scanner may look into a file for a moment }
  for Attempt := 1 to 3 do
  begin
    Result := InUse(Root + '\bin\rave.exe') or InUse(Root + '\ExternBin\python\python.exe') or
      InUse(Root + '\ExternBin\R\bin\x64\R.dll') or InUse(Root + '\ExternBin\conda\python.exe') or
      InUse(Root + '\ExternBin\conda\envs\rave-rpymat-conda-env\python.exe') or
      InUse(Root + '\ExternBin\nodejs\node.exe');
    if not Result then
      Exit;
    Sleep(1000);
  end;
end;

{ The security id of this account (S-1-5-21-...), or nothing when Windows does not tell it }
function AccountId: String;
var
  Status, Start: Integer;
  Output: TExecOutput;
begin
  Result := '';
  try
    { whoami prints "<computer>\<name>","<security id>" }
    if ExecAndCaptureOutput(ExpandConstant('{sys}\whoami.exe'), '/user /fo csv /nh', '', SW_HIDE,
        ewWaitUntilTerminated, Status, Output) and (Status = 0) and (GetArrayLength(Output.StdOut) > 0) then
    begin
      Start := Pos('","S-1-', Output.StdOut[0]);
      if Start > 0 then
        Result := RemoveQuotes(Copy(Output.StdOut[0], Start + 2, MaxInt));
    end;
  except
    Log(GetExceptionMessage);
  end;
end;

{ Makes the folder of the programs in ProgramData, which every account can write to, and closes it
  to the others: only this account, administrators and Windows itself may use it. Its owner would not
  do for the account: files that a setup started as administrator makes belong to the administrators. }
function MakeClosedFolder(Folder: String): Boolean;
var
  Account: String;
  Status: Integer;
begin
  Account := AccountId;
  Result := (Account <> '') and CreateDir(Folder);
  if not Result then
    Exit;
  Result := Exec(ExpandConstant('{sys}\icacls.exe'), AddQuotes(Folder) + ' /inheritance:r /grant:r *' + Account +
    ':(OI)(CI)F *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)F', '', SW_HIDE, ewWaitUntilTerminated, Status) and
    (Status = 0) and
    { What another account put in here before the folder was closed }
    DelTree(Folder + '\*', False, True, True);
  if not Result then
    RemoveDir(Folder);
end;

{ Moves a folder to `Target`, where nothing else stays. A program that has just ended, or a virus
  scanner, may keep a file open for a moment. }
function MoveFolder(Folder, Target: String): Boolean;
var
  Attempt: Integer;
begin
  for Attempt := 1 to 5 do
  begin
    DelTree(Target, True, True, True);
    Result := RenameFile(Folder, Target);
    if Result then
      Exit;
    Sleep(1000);
  end;
end;

{ Puts a RAVE that is there aside; it comes back when this one cannot be installed }
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  I: Integer;
begin
  Result := '';
  Programs := ExpandConstant('{app}');
  if DirExists(Programs) then
  begin
    if RaveRuns(Programs) then
    begin
      Result := 'RAVE is running. Stop its sessions and jobs in RAVE''s launcher, and close the window of the ' +
        'launcher.';
      Exit;
    end;
    if not (FileExists(Programs + '\bin\rave.exe') or DirExists(Programs + '\ExternBin')) then
    begin
      Result := 'The folder ' + Programs + ' is not RAVE''s. Rename it or move it.';
      Exit;
    end;
    I := 1;
    while DirExists(Programs + '.old' + IntToStr(I)) do
      I := I + 1;
    if not MoveFolder(Programs, Programs + '.old' + IntToStr(I)) then
    begin
      Result := 'A program or a window uses the folder ' + Programs + '. Close it.';
      Exit;
    end;
    Before := Programs + '.old' + IntToStr(I);
    RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#Id}_is1', 'DisplayVersion',
      VersionBefore);
  end;
  if PathStartsWith(Programs, ExpandConstant('{#ProgramData}\RAVE-'), True) and not MakeClosedFolder(Programs) then
    Result := 'Cannot make the folder ' + Programs + ' for this account alone.';
end;

procedure PutBack;
begin
  if Before <> '' then
  begin
    if MoveFolder(Before, Programs) then
      Log('The RAVE that was there before is back')
    else
      Log('The RAVE that was there before is still in ' + Before);
    Before := '';
  end;
end;

procedure Said(const Line: String; const Error, FirstLine: Boolean);
begin
  Log(Line);
  if Trim(Line) <> '' then
    LastLine := Trim(Line);
  WizardForm.FilenameLabel.Caption := LastLine;
end;

{ Every file is copied: sets RAVE up. When that fails, the RAVE that was there comes back. }
procedure CurStepChanged(CurStep: TSetupStep);
var
  Status: Integer;
begin
  if CurStep <> ssPostInstall then
    Exit;
  WizardForm.StatusLabel.Caption := 'Setting up RAVE ...';
  WizardForm.ProgressGauge.Style := npbstMarquee;
  try
    if not ExecAndLogOutput(Programs + '\ExternBin\python\python.exe',
        AddQuotes(Programs + '\current\postinstall.py') + ' ' + AddQuotes(Programs), '', SW_SHOWNORMAL,
        ewWaitUntilTerminated, Status, @Said) then
      Problem := SysErrorMessage(Status)
    else if Status <> 0 then
      Problem := LastLine;
  except
    Problem := GetExceptionMessage;
  end;
  WizardForm.ProgressGauge.Style := npbstNormal;
  if Problem = '' then
    Before := ''
  else
  begin
    Log('RAVE could not be set up: ' + Problem);
    if Before <> '' then
    begin
      PutBack;
      RegWriteStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#Id}_is1', 'DisplayVersion',
        VersionBefore);
      Problem := Problem + #13#10#13#10 + 'The RAVE that was there before is back.';
    end;
  end;
end;

function IsSetUp: Boolean;
begin
  Result := Problem = '';
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if (CurPageID = wpFinished) and not IsSetUp then
  begin
    WizardForm.FinishedHeadingLabel.Caption := 'RAVE could not be set up';
    WizardForm.FinishedLabel.Caption := Problem + #13#10#13#10 + 'All that was done is in ' + ExpandConstant('{log}');
  end;
end;

{ The exit status of a silent install says that it failed too }
function GetCustomSetupExitCode: Integer;
begin
  Result := 0;
  if not IsSetUp then
    Result := 4;
end;

{ Cancelled, or stopped by an error, before every file was there }
procedure DeinitializeSetup;
begin
  PutBack;
end;

function InitializeUninstall: Boolean;
begin
  Result := not RaveRuns(ExpandConstant('{app}'));
  if not Result then
    SuppressibleMsgBox('RAVE is running. Stop its sessions and jobs in RAVE''s launcher, and close the window of ' +
      'the launcher. Then remove RAVE again.', mbError, MB_OK, IDOK);
end;
