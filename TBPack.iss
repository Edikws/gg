; Include in a per-user Inno Setup 6 installer after building out\TBClient.exe.
; SourceDir must be the project root. The game must be supplied separately.
; Set TBPackNoIcons if your main installer already defines the shortcuts.
; Set TBPackDesktopIcon to also create a desktop shortcut for this user.
; The public verification key must come from the publisher's trusted PC.
#define TBPackPublic GetEnv("LOCALAPPDATA") + "\TBClientPublisher\tb-public.xml"
[Files]
Source: "out\TBClient.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#TBPackPublic}"; DestName: "tb-public.xml"; DestDir: "{app}"; Flags: onlyifdoesntexist
Source: "tb-pack-revision.txt"; DestDir: "{app}"; Flags: onlyifdoesntexist

#ifndef TBPackNoIcons
[Icons]
Name: "{userprograms}\TBClient"; Filename: "{app}\TBClient.exe"; WorkingDir: "{app}"
Name: "{userprograms}\TBClient Profile"; Filename: "{app}\TBClient.exe"; Parameters: "--profile"; WorkingDir: "{app}"
#ifdef TBPackDesktopIcon
Name: "{userdesktop}\TBClient"; Filename: "{app}\TBClient.exe"; WorkingDir: "{app}"
#endif
#endif
