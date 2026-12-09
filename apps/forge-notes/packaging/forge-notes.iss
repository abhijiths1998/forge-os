; Forge Notes for Windows: Inno Setup script, built by
; .github/workflows/forge-notes.yml (iscc /DAppVersion=x.y.z /DSource=<dir> ...).
; A per-user install (no admin prompt). Uninstalling keeps your notes
; (Documents\Forge Notes) and the downloaded speech model.
;
; The "AI notes" page offers a model that runs on this computer (for people
; without Claude Code): forge-notes-rec local-ai picks the one that fits, and
; local-ai install sets up Ollama and the model at the end of the install.
#ifndef AppVersion
  #define AppVersion "1.1.0"
#endif
#ifndef Source
  #define Source "..\build\windows\x64\runner\Release"
#endif

; The Visual C++ runtime ships inside the install (copied beside each exe by
; the workflow), so the app starts on a PC without the redistributable.
; Refuse to build an installer that lacks it.
#if !FileExists(Source + "\vcruntime140.dll") || !FileExists(Source + "\vcruntime140_1.dll") || !FileExists(Source + "\msvcp140.dll")
  #error The Visual C++ runtime DLLs (vcruntime140, vcruntime140_1, msvcp140) are missing from the Source folder.
#endif
#if !FileExists(Source + "\tools\whisper\vcruntime140.dll")
  #error The Visual C++ runtime DLLs are missing from tools\whisper.
#endif

[Setup]
AppId={{6B0E7C1E-3F0B-4C51-9A7E-F04E5E0A11CE}
AppName=Forge Notes
AppVersion={#AppVersion}
AppPublisher=Forge OS
DefaultDirName={localappdata}\Programs\Forge Notes
DefaultGroupName=Forge Notes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputBaseFilename=ForgeNotesSetup-{#AppVersion}-x64
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\forge-notes.exe
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
; The app holds this while it runs (windows/runner/main.cpp).
AppMutex=ForgeNotesSingleInstance

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#Source}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
; Also unpacked early, for the "AI notes" page to look at this computer.
Source: "{#Source}\forge-notes-rec.exe"; Flags: dontcopy

[Icons]
Name: "{autoprograms}\Forge Notes"; Filename: "{app}\forge-notes.exe"
Name: "{autodesktop}\Forge Notes"; Filename: "{app}\forge-notes.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\forge-notes.exe"; Description: "{cm:LaunchProgram,Forge Notes}"; Flags: nowait postinstall skipifsilent

[Code]
var
  AiPage: TInputOptionWizardPage;
  AiLooked, AiOffered: Boolean;
  AiModel: String;

// The value of Key in key=value lines.
function KvGet(const Lines: TArrayOfString; const Key: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(Lines) - 1 do
    if Pos(Key + '=', Lines[I]) = 1 then
    begin
      Result := Copy(Lines[I], Length(Key) + 2, MaxInt);
      Exit;
    end;
end;

procedure InitializeWizard;
begin
  AiPage := CreateInputOptionPage(wpSelectTasks, 'AI notes',
    'Notes from your recordings, written by an AI model.', '', False, False);
  AiPage.Add('');
end;

// Fills in the AI notes page from forge-notes-rec local-ai. False when there
// is nothing to offer: the model is already set up, or the computer has too
// little memory for one.
function LookAtComputer: Boolean;
var
  Exe, OutFile, Text, Model, Size: String;
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := False;
  ExtractTemporaryFile('forge-notes-rec.exe');
  Exe := ExpandConstant('{tmp}\forge-notes-rec.exe');
  OutFile := ExpandConstant('{tmp}\local-ai.txt');
  if not Exec(ExpandConstant('{cmd}'), '/C ""' + Exe + '" local-ai > "' + OutFile + '" 2>&1"', '',
      SW_HIDE, ewWaitUntilTerminated, Code) then Exit;
  if not LoadStringsFromFile(OutFile, Lines) then Exit;
  Model := KvGet(Lines, 'recommended');
  if (Model = '') or (KvGet(Lines, 'ready') = 'yes') then Exit;
  AiModel := Model;
  Size := KvGet(Lines, 'recommended_gb') + ' GB';
  if KvGet(Lines, 'claude') = 'yes' then
    Text := 'Claude Code is installed, so Forge Notes writes the notes with Claude. You can also set up a ' +
      'model that runs on this computer, so your recordings never leave it.'
  else
    Text := 'Claude Code isn''t installed on this computer, so Forge Notes can write the notes with a model ' +
      'that runs here instead: private, nothing is sent anywhere. Without one, recordings get a transcript only.';
  Text := Text + #13#10#13#10 + 'Recommended: ' + Model + ', picked for ' + KvGet(Lines, 'why') + '.';
  if KvGet(Lines, 'ollama') = 'no' then
  begin
    Text := Text + ' It runs in Ollama, which is installed too.';
    Size := Size + ', plus about 2 GB for Ollama';
  end;
  AiPage.SubCaptionLabel.WordWrap := True;
  AiPage.SubCaptionLabel.AutoSize := True;
  AiPage.SubCaptionLabel.Caption := Text + #13#10#13#10 +
    'The download happens at the end of the install and can take a while. You can untick this and run this setup again later.';
  // The page was laid out for an empty text: put the tick box below it.
  AiPage.CheckListBox.Top := AiPage.SubCaptionLabel.Top + AiPage.SubCaptionLabel.Height + ScaleY(12);
  AiPage.CheckListBox.Height := AiPage.SurfaceHeight - AiPage.CheckListBox.Top;
  AiPage.CheckListBox.ItemCaption[0] := 'Download and set up ' + Model + ' (' + Size + ')';
  AiPage.Values[0] := KvGet(Lines, 'claude') <> 'yes';
  Result := True;
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := False;
  if PageID = AiPage.ID then
  begin
    if not AiLooked then
    begin
      AiLooked := True;
      AiOffered := LookAtComputer;
    end;
    Result := not AiOffered;
  end;
end;

// Runs forge-notes-rec local-ai install and shows the progress it writes.
procedure SetUpLocalAi;
var
  Page: TOutputProgressWizardPage;
  Status, Done, Err, Beat, LastBeat, Step: String;
  Lines: TArrayOfString;
  Code, Percent, Quiet: Integer;
begin
  Status := ExpandConstant('{tmp}\ai-status.txt');
  DeleteFile(Status);
  Page := CreateOutputProgressPage('Setting up AI notes',
    'Downloading ' + AiModel + ' and getting it ready. This can take a while on a slow connection.');
  Page.Show;
  try
    Done := '';
    Err := '';
    if not Exec(ExpandConstant('{app}\forge-notes-rec.exe'), 'local-ai install ' + AiModel + ' --status "' + Status + '"',
        '', SW_HIDE, ewNoWait, Code) then
    begin
      Done := 'error';
      Err := SysErrorMessage(Code);
    end;
    LastBeat := '';
    Quiet := 0;
    while Done = '' do
    begin
      Sleep(250);
      Quiet := Quiet + 1;
      if LoadStringsFromFile(Status, Lines) then
      begin
        Done := KvGet(Lines, 'done');
        Err := KvGet(Lines, 'error');
        Beat := KvGet(Lines, 'beat');
        if Beat <> LastBeat then
        begin
          LastBeat := Beat;
          Quiet := 0;
        end;
        Step := KvGet(Lines, 'step');
        if Step <> '' then Page.SetText(Step, '');
        Percent := StrToIntDef(KvGet(Lines, 'percent'), -1);
        if Percent >= 0 then
          Page.SetProgress(Percent, 100)
        else
          Page.SetProgress(0, 0);
      end
      else
        Page.SetProgress(0, 0);
      // It writes every 2 seconds while it runs: a minute of silence means it stopped.
      if Quiet > 240 then
      begin
        Done := 'error';
        Err := 'The setup of the AI model stopped unexpectedly.';
      end;
    end;
  finally
    Page.Hide;
  end;
  if Done <> 'ok' then
    MsgBox('AI notes could not be set up:' + #13#10#13#10 + Err + #13#10#13#10 +
      'Forge Notes still writes transcripts. To try again, run this setup again.', mbError, MB_OK);
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and AiOffered and AiPage.Values[0] and not WizardSilent then
    SetUpLocalAi;
end;
