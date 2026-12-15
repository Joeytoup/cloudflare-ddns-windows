; Inno Setup 6 script for Cloudflare DDNS for Windows.
; Build:  ISCC.exe /DMyAppVersion=2.1.0 cloudflare-ddns.iss
; The wizard collects the Cloudflare settings, writes config.json into
; {commonappdata}\CloudflareDDNS, then runs install.ps1 (shipped next to
; cloudflare-ddns.ps1) which locks down the folder ACL and registers the
; SYSTEM scheduled task. Task/ACL logic lives only in install.ps1.

#ifndef MyAppVersion
  #define MyAppVersion "2.1.0"
#endif
#define MyAppName "Cloudflare DDNS for Windows"
#define MyAppPublisher "Joeytoup"
#define MyAppURL "https://github.com/Joeytoup/cloudflare-ddns-windows"

[Setup]
AppId={{8F4C2A61-3D7E-4B90-9A15-6C2E7D5B1F04}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
DefaultDirName={commonappdata}\CloudflareDDNS
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=admin
OutputDir=output
OutputBaseFilename=cloudflare-ddns-windows-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
UninstallDisplayName={#MyAppName}
; The payload is scripts only; no architecture-specific binaries.
ArchitecturesAllowed=x86compatible x64compatible arm64
ArchitecturesInstallIn64BitMode=x64compatible arm64

[Languages]
; English only on purpose: the Simplified Chinese language file is not
; bundled with Inno Setup, and the build must not depend on downloading it.
; Field explanations in Chinese are in README.md.
Name: "english"; MessagesFile: "compiler:Default.isl"

[Files]
Source: "..\cloudflare-ddns.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\install.ps1"; DestDir: "{app}"; Flags: ignoreversion

[UninstallRun]
; Remove the scheduled task first; config.json and logs are kept, matching
; "install.ps1 -Uninstall" semantics. Delete the folder manually (or use
; install.ps1 -Uninstall -Purge from the zip) to remove the token too.
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; \
  Parameters: "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ""{app}\install.ps1"" -Uninstall"; \
  Flags: runhidden waituntilterminated; RunOnceId: "RemoveDdnsTask"

[Code]
var
  ConfigPage: TWizardPage;
  TokenEdit: TPasswordEdit;
  ZoneEdit: TNewEdit;
  RecordsEdit: TNewEdit;
  IntervalEdit: TNewEdit;
  ExistingConfig: String;

function JsonEscape(const S: String): String;
var
  I: Integer;
  C: Char;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if C = '"' then Result := Result + '\"'
    else if C = '\' then Result := Result + '\\'
    else if C = #8 then Result := Result + '\b'
    else if C = #9 then Result := Result + '\t'
    else if C = #10 then Result := Result + '\n'
    else if C = #12 then Result := Result + '\f'
    else if C = #13 then Result := Result + '\r'
    else if Ord(C) < 32 then Result := Result + Format('\u%.4x', [Ord(C)])
    else Result := Result + C;
  end;
end;

{ Read a JSON string starting at the opening quote at position P (1-based).
  Returns the unescaped value; P ends just past the closing quote.
  Returns '' and leaves P unchanged on malformed input. }
function ReadJsonString(const S: String; var P: Integer): String;
var
  Hex: String;
  Code: Integer;
begin
  Result := '';
  if (P > Length(S)) or (S[P] <> '"') then Exit;
  Inc(P);
  while P <= Length(S) do
  begin
    if S[P] = '"' then
    begin
      Inc(P);
      Exit;
    end
    else if (S[P] = '\') and (P < Length(S)) then
    begin
      Inc(P);
      case S[P] of
        'n': Result := Result + #10;
        'r': Result := Result + #13;
        't': Result := Result + #9;
        'b': Result := Result + #8;
        'f': Result := Result + #12;
        'u':
          begin
            Hex := Copy(S, P + 1, 4);
            Code := StrToInt64Def('$' + Hex, -1);
            if Code >= 0 then
            begin
              Result := Result + Chr(Code);
              P := P + 4;
            end;
          end;
      else
        Result := Result + S[P];
      end;
      Inc(P);
    end
    else
    begin
      Result := Result + S[P];
      Inc(P);
    end;
  end;
  { Unterminated string: treat as parse failure. }
  Result := '';
end;

{ Find "Key" : and return the position of the value, or 0. }
function FindJsonValue(const S, Key: String): Integer;
var
  P: Integer;
begin
  Result := 0;
  P := Pos('"' + Key + '"', S);
  if P = 0 then Exit;
  P := P + Length(Key) + 2;
  while (P <= Length(S)) and (S[P] <> ':') do Inc(P);
  if P > Length(S) then Exit;
  Inc(P);
  while (P <= Length(S)) and ((S[P] = ' ') or (S[P] = #9) or
    (S[P] = #10) or (S[P] = #13)) do Inc(P);
  if P <= Length(S) then Result := P;
end;

function ExtractJsonString(const S, Key: String): String;
var
  P: Integer;
begin
  Result := '';
  P := FindJsonValue(S, Key);
  if P > 0 then Result := ReadJsonString(S, P);
end;

{ RecordName may be a string or an array of strings; return comma-joined. }
function ExtractRecordNames(const S: String): String;
var
  P: Integer;
  Item: String;
begin
  Result := '';
  P := FindJsonValue(S, 'RecordName');
  if P = 0 then Exit;
  if S[P] = '"' then
    Result := ReadJsonString(S, P)
  else if S[P] = '[' then
  begin
    Inc(P);
    while P <= Length(S) do
    begin
      while (P <= Length(S)) and (S[P] <> '"') and (S[P] <> ']') do Inc(P);
      if (P > Length(S)) or (S[P] = ']') then Break;
      Item := ReadJsonString(S, P);
      if Item <> '' then
      begin
        if Result <> '' then Result := Result + ', ';
        Result := Result + Item;
      end;
    end;
  end;
end;

{ Raw JSON value (number, string, array or object) for optional keys we
  carry over untouched on upgrade, e.g. MinAgree, RejectIPs, IpSources. }
function ExtractRawValue(const S, Key: String): String;
var
  P, Start, Depth: Integer;
  InStr: Boolean;
begin
  Result := '';
  P := FindJsonValue(S, Key);
  if P = 0 then Exit;
  Start := P;
  if S[P] = '"' then
  begin
    ReadJsonString(S, P);
    Result := Copy(S, Start, P - Start);
    Exit;
  end;
  Depth := 0;
  InStr := False;
  while P <= Length(S) do
  begin
    if InStr then
    begin
      if S[P] = '\' then Inc(P)
      else if S[P] = '"' then InStr := False;
    end
    else if S[P] = '"' then InStr := True
    else if (S[P] = '[') or (S[P] = '{') then Inc(Depth)
    else if (S[P] = ']') or (S[P] = '}') then
    begin
      if Depth = 0 then Break;
      Dec(Depth);
      if Depth = 0 then
      begin
        Inc(P);
        Break;
      end;
    end
    else if (S[P] = ',') and (Depth = 0) then Break;
    Inc(P);
  end;
  Result := Trim(Copy(S, Start, P - Start));
end;

function AddLabel(Page: TWizardPage; const Caption: String; Top: Integer): Integer;
var
  Lbl: TNewStaticText;
begin
  Lbl := TNewStaticText.Create(Page);
  Lbl.Parent := Page.Surface;
  Lbl.Left := 0;
  Lbl.Top := Top;
  Lbl.Width := Page.SurfaceWidth;
  Lbl.Caption := Caption;
  Result := Top + Lbl.Height + ScaleY(4);
end;

procedure InitializeWizard;
var
  Y: Integer;
  ConfigPath: String;
  Raw: AnsiString;
begin
  ConfigPage := CreateCustomPage(wpWelcome, 'Cloudflare settings',
    'These values are written to config.json on this computer only. ' +
    'Create the token in Cloudflare with the "Edit zone DNS" template, ' +
    'limited to the one zone, and create the A record there first.');

  Y := 0;
  Y := AddLabel(ConfigPage, 'Cloudflare API token:', Y);
  TokenEdit := TPasswordEdit.Create(ConfigPage);
  TokenEdit.Parent := ConfigPage.Surface;
  TokenEdit.Left := 0;
  TokenEdit.Top := Y;
  TokenEdit.Width := ConfigPage.SurfaceWidth;
  Y := Y + TokenEdit.Height + ScaleY(10);

  Y := AddLabel(ConfigPage, 'Zone ID (right side of the zone overview page):', Y);
  ZoneEdit := TNewEdit.Create(ConfigPage);
  ZoneEdit.Parent := ConfigPage.Surface;
  ZoneEdit.Left := 0;
  ZoneEdit.Top := Y;
  ZoneEdit.Width := ConfigPage.SurfaceWidth;
  Y := Y + ZoneEdit.Height + ScaleY(10);

  Y := AddLabel(ConfigPage,
    'Record name(s) to keep updated, comma-separated for several:', Y);
  RecordsEdit := TNewEdit.Create(ConfigPage);
  RecordsEdit.Parent := ConfigPage.Surface;
  RecordsEdit.Left := 0;
  RecordsEdit.Top := Y;
  RecordsEdit.Width := ConfigPage.SurfaceWidth;
  RecordsEdit.Text := 'ddns.example.com';
  Y := Y + RecordsEdit.Height + ScaleY(10);

  Y := AddLabel(ConfigPage, 'Check interval in minutes (1-1440):', Y);
  IntervalEdit := TNewEdit.Create(ConfigPage);
  IntervalEdit.Parent := ConfigPage.Surface;
  IntervalEdit.Left := 0;
  IntervalEdit.Top := Y;
  IntervalEdit.Width := ScaleX(80);
  IntervalEdit.Text := '5';

  { Upgrade: prefill from the existing config.json. Any parse failure just
    leaves the fields for the user to fill in; it never blocks setup. }
  ExistingConfig := '';
  ConfigPath := ExpandConstant('{commonappdata}\CloudflareDDNS\config.json');
  if FileExists(ConfigPath) and LoadStringFromFile(ConfigPath, Raw) then
  begin
    ExistingConfig := String(Raw);
    if ExtractJsonString(ExistingConfig, 'ApiToken') <> '' then
      TokenEdit.Text := ExtractJsonString(ExistingConfig, 'ApiToken');
    if ExtractJsonString(ExistingConfig, 'ZoneId') <> '' then
      ZoneEdit.Text := ExtractJsonString(ExistingConfig, 'ZoneId');
    if ExtractRecordNames(ExistingConfig) <> '' then
      RecordsEdit.Text := ExtractRecordNames(ExistingConfig);
  end;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  Interval: Integer;
begin
  Result := True;
  if CurPageID = ConfigPage.ID then
  begin
    if Trim(TokenEdit.Text) = '' then
    begin
      MsgBox('Please enter the Cloudflare API token.', mbError, MB_OK);
      Result := False;
      Exit;
    end;
    if Trim(ZoneEdit.Text) = '' then
    begin
      MsgBox('Please enter the Zone ID.', mbError, MB_OK);
      Result := False;
      Exit;
    end;
    if Trim(RecordsEdit.Text) = '' then
    begin
      MsgBox('Please enter at least one record name.', mbError, MB_OK);
      Result := False;
      Exit;
    end;
    Interval := StrToInt64Def(Trim(IntervalEdit.Text), 0);
    if (Interval < 1) or (Interval > 1440) then
    begin
      MsgBox('Check interval must be a whole number of minutes, 1 to 1440.',
        mbError, MB_OK);
      Result := False;
      Exit;
    end;
  end;
end;

function BuildConfigJson: String;
var
  Records, Item, Raw: String;
  P: Integer;
  First: Boolean;
  Keys: array[0..3] of String;
  I: Integer;
begin
  Records := '';
  First := True;
  P := 1;
  while P <= Length(RecordsEdit.Text) do
  begin
    Item := '';
    while (P <= Length(RecordsEdit.Text)) and (RecordsEdit.Text[P] <> ',') do
    begin
      Item := Item + RecordsEdit.Text[P];
      Inc(P);
    end;
    Inc(P);
    Item := Trim(Item);
    if Item <> '' then
    begin
      if not First then Records := Records + ', ';
      Records := Records + '"' + JsonEscape(Item) + '"';
      First := False;
    end;
  end;
  if Pos(',', Records) = 0 then
    { Single record: keep the plain string form. }
    Result := '{' + #13#10 +
      '  "ApiToken": "' + JsonEscape(Trim(TokenEdit.Text)) + '",' + #13#10 +
      '  "ZoneId": "' + JsonEscape(Trim(ZoneEdit.Text)) + '",' + #13#10 +
      '  "RecordName": ' + Records
  else
    Result := '{' + #13#10 +
      '  "ApiToken": "' + JsonEscape(Trim(TokenEdit.Text)) + '",' + #13#10 +
      '  "ZoneId": "' + JsonEscape(Trim(ZoneEdit.Text)) + '",' + #13#10 +
      '  "RecordName": [' + Records + ']';

  { Carry optional settings over from the previous config, untouched. }
  Keys[0] := 'MinAgree';
  Keys[1] := 'RejectIPs';
  Keys[2] := 'RecheckHours';
  Keys[3] := 'IpSources';
  for I := 0 to 3 do
  begin
    Raw := ExtractRawValue(ExistingConfig, Keys[I]);
    if Raw <> '' then
      Result := Result + ',' + #13#10 + '  "' + Keys[I] + '": ' + Raw;
  end;
  Result := Result + #13#10 + '}' + #13#10;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  ResultCode: Integer;
  Params: String;
begin
  if CurStep = ssPostInstall then
  begin
    if not SaveStringToFile(ExpandConstant('{app}\config.json'),
      AnsiString(BuildConfigJson), False) then
    begin
      MsgBox('Could not write config.json. Setup cannot continue.',
        mbError, MB_OK);
      Exit;
    end;
    { Reuse install.ps1 for the folder ACL and the scheduled task. It runs
      elevated because setup itself is elevated, keeps the config.json just
      written, and test-runs the DDNS script at the end. }
    Params := '-NoProfile -ExecutionPolicy Bypass -File "' +
      ExpandConstant('{app}\install.ps1') + '" -IntervalMinutes ' +
      Trim(IntervalEdit.Text);
    if not Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
      Params, ExpandConstant('{app}'), SW_SHOW, ewWaitUntilTerminated,
      ResultCode) or (ResultCode <> 0) then
      MsgBox('install.ps1 reported a problem (exit code ' +
        IntToStr(ResultCode) + '). The files and config.json are in place; ' +
        'run install.ps1 from an Administrator PowerShell to finish, ' +
        'or see README.md.', mbError, MB_OK);
  end;
end;
