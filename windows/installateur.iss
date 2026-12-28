; Installateur Windows, fait par « Installateurs » sur GitHub :
;   ISCC.exe /DVersion=x.y.z windows\installateur.iss
; Non signé et sans droits d'administrateur : chaque personne l'installe pour
; elle-même. Les données (session, saisies non envoyées, copie hors ligne) sont
; ailleurs, dans AppData : ni une mise à jour ni la désinstallation n'y touchent.

#ifndef Version
  #error Version absente : /DVersion=x.y.z
#endif

[Setup]
; Ne jamais changer AppId : Windows y reconnaît l'application à mettre à jour.
AppId={{BD6F7BA2-2FD3-49EC-8EC4-82627D9DB669}
AppName=Livre de Caisse
AppVersion={#Version}
AppVerName=Livre de Caisse {#Version}
AppPublisher=Radio Maniema Libertés
VersionInfoVersion={#Version}
; Le même nom que dans runner/main.cpp : l'installateur demande de fermer
; l'application avant de la remplacer.
AppMutex=cd.maniemalibertes.livredecaisse
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
DefaultDirName={autopf}\Livre de Caisse
DisableDirPage=yes
DisableProgramGroupPage=yes
SetupIconFile=runner\resources\app_icon.ico
UninstallDisplayIcon={app}\livre_de_caisse.exe
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
OutputDir=..\remise
OutputBaseFilename=Livre-de-Caisse-{#Version}-Setup

[Languages]
Name: "francais"; MessagesFile: "compiler:Languages\French.isl"

[Tasks]
Name: "bureau"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[InstallDelete]
; Ressources du programme de la version d'avant, remplacées en entier.
Type: filesandordirs; Name: "{app}\data"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Livre de Caisse"; Filename: "{app}\livre_de_caisse.exe"
Name: "{autodesktop}\Livre de Caisse"; Filename: "{app}\livre_de_caisse.exe"; Tasks: bureau

[Run]
Filename: "{app}\livre_de_caisse.exe"; Description: "{cm:LaunchProgram,Livre de Caisse}"; Flags: nowait postinstall skipifsilent
