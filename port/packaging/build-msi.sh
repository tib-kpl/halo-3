#!/usr/bin/env bash
# Build a deterministic per-user Windows Installer (.msi) using wixl (msitools).
# No installer stub, elevation or automatic launch. Only the Launch button starts the app.
set -euo pipefail

stage_dir=""
icon_file=""
out_file=""
app_version="0.0.0"
product_name=""
short_name=""
manufacturer=""
install_folder=""
upgrade_code=""
reg_key=""
launcher_exe=""
obsolete_bin=()
help_url=""
cleanup_files=""

while [[ $# -gt 0 ]]; do
  case $1 in
    --stage)          stage_dir=$2; shift 2 ;;
    --icon)           icon_file=$2; shift 2 ;;
    --out)            out_file=$2; shift 2 ;;
    --version)        app_version=$2; shift 2 ;;
    --product-name)   product_name=$2; shift 2 ;;
    --short-name)     short_name=$2; shift 2 ;;
    --manufacturer)   manufacturer=$2; shift 2 ;;
    --install-folder) install_folder=$2; shift 2 ;;
    --upgrade-code)   upgrade_code=$2; shift 2 ;;
    --reg-key)        reg_key=$2; shift 2 ;;
    --launcher-exe)   launcher_exe=$2; shift 2 ;;
    --obsolete-bin)   obsolete_bin+=("$2"); shift 2 ;;
    --help-url)       help_url=$2; shift 2 ;;
    --cleanup-files)  cleanup_files=$2; shift 2 ;;
    *) echo "build-msi.sh: unknown option: $1" >&2; exit 2 ;;
  esac
done

for req in stage_dir icon_file out_file product_name short_name manufacturer install_folder upgrade_code reg_key launcher_exe; do
  if [[ -z ${!req} ]]; then
    echo "build-msi.sh: missing required option for $req" >&2
    exit 2
  fi
done

# Derive a valid MSI Major.Minor.Build version (0..255 . 0..255 . 0..65535)
msi_ver=$(printf '%s' "$app_version" | sed -nE 's/^[vV]?([0-9]+)\.([0-9]+)\.([0-9]+).*/\1.\2.\3/p')
if [[ -z $msi_ver ]]; then
  msi_ver="0.0.1"
fi

# Deterministic RFC-4122-style uppercase GUID from sha256(seed)
det_guid() {
  local h
  h=$(printf '%s' "$1" | sha256sum | cut -c1-32 | tr 'a-f' 'A-F')
  # Set version 5 nibble and RFC variant nibble
  printf '%s-%s-5%s-8%s-%s' \
    "${h:0:8}" "${h:8:4}" "${h:13:3}" "${h:17:3}" "${h:20:12}"
}

xml_esc() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'
}

# wixl 0.101 copies Name verbatim. MSI Filename fields need short|long
# syntax for names with spaces or names that do not fit in 8.3.
msi_name() {
  local name=$1 alias
  if [[ ! $name =~ ^[a-zA-Z0-9_-]{1,8}(\.[a-zA-Z0-9_-]{1,3})?$ ]]; then
    alias=$(printf '%s' "$name" | sha256sum | cut -c1-8)
    printf '%s' "${alias^^}"
    if [[ $name =~ \.([a-zA-Z0-9_-]{1,3})$ ]]; then
      printf '.%s' "${BASH_REMATCH[1]^^}"
    fi
    printf '|'
  fi
  xml_esc "$name"
}

product_guid=$(det_guid "${upgrade_code}:product:${app_version}:${msi_ver}")
sm_guid=$(det_guid "${upgrade_code}:shortcuts:startmenu")
desk_guid=$(det_guid "${upgrade_code}:shortcuts:desktop")
cleanup_guid=$(det_guid "${upgrade_code}:cleanup:root")
bin_cleanup_guid=$(det_guid "${upgrade_code}:cleanup:bin")

work_dir=$(mktemp -d /tmp/msi-build.XXXXXX)
trap 'rm -rf "$work_dir"' EXIT
wxs="$work_dir/installer.wxs"

# Collect sorted directories and files under stage_dir
mapfile -t rel_files < <(cd "$stage_dir" && find . -type f -printf '%P\n' | LC_ALL=C sort)
if (( ${#rel_files[@]} == 0 )); then
  echo "build-msi.sh: no files found in $stage_dir" >&2
  exit 1
fi

declare -a comp_ids=()
declare -A dir_id_map=()
dir_id_map["."]="INSTALLFOLDER"
launcher_id=""

make_id() {
  local prefix=$1 key=$2 h
  h=$(printf '%s' "$key" | sha256sum | cut -c1-16)
  printf '%s_%s' "$prefix" "$h"
}

# Register all unique relative directories
declare -a all_dirs=()
for f in "${rel_files[@]}"; do
  d=$(dirname "$f")
  while [[ $d != "." ]]; do
    if [[ -z ${dir_id_map[$d]+x} ]]; then
      dir_id_map[$d]=$(make_id "DIR" "$d")
      all_dirs+=("$d")
    fi
    d=$(dirname "$d")
  done
done

# Sort directories by depth then lexicographically
if (( ${#all_dirs[@]} > 0 )); then
  mapfile -t all_dirs < <(printf '%s\n' "${all_dirs[@]}" | awk '{ n=gsub(/\//,"/"); print n "\t" $0 }' | LC_ALL=C sort -t$'\t' -k1,1n -k2,2 | cut -f2-)
fi

# Group files by directory
declare -A dir_files=()
for f in "${rel_files[@]}"; do
  d=$(dirname "$f")
  if [[ -n ${dir_files[$d]:-} ]]; then
    dir_files[$d]+=$'\n'"$f"
  else
    dir_files[$d]="$f"
  fi
done

emit_dir_tree() {
  local parent=$1 indent=$2
  local d p name id
  for d in "${all_dirs[@]}"; do
    p=$(dirname "$d")
    if [[ $p == "$parent" ]]; then
      name=$(basename "$d")
      id=${dir_id_map[$d]}
      printf '%s<Directory Id="%s" Name="%s">\n' "$indent" "$id" "$(msi_name "$name")" >> "$wxs"
      emit_dir_tree "$d" "$indent  "
      printf '%s</Directory>\n' "$indent" >> "$wxs"
    fi
  done
}

cat > "$wxs" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<Wix xmlns="http://schemas.microsoft.com/wix/2006/wi">
  <Product Id="${product_guid}"
           Name="$(xml_esc "$product_name")"
           Language="1033"
           Version="${msi_ver}"
           Manufacturer="$(xml_esc "$manufacturer")"
           UpgradeCode="${upgrade_code}">
    <Package InstallerVersion="405"
             Compressed="yes"
             InstallScope="perUser"
             Description="$(xml_esc "$product_name") (${app_version})"
             Comments="$(xml_esc "$product_name") per-user installer (no administrator privileges required)" />

    <MajorUpgrade DowngradeErrorMessage="A newer version of $(xml_esc "$short_name") is already installed." />
    <!-- Register the new components before retiring the old MSI. Older
         packages can remove an empty Desktop before we write the shortcut.
         Keep both steps inside the transaction so a failure can roll back. -->
    <InstallExecuteSequence>
      <InstallExecute Sequence="6500" />
      <RemoveExistingProducts After="InstallExecute" />
    </InstallExecuteSequence>
    <Media Id="1" Cabinet="app.cab" EmbedCab="yes" />

    <Icon Id="AppIcon.ico" SourceFile="$(xml_esc "$icon_file")" />
    <Binary Id="SetupIcon" SourceFile="$(xml_esc "$icon_file")" />
    <Property Id="ARPPRODUCTICON" Value="AppIcon.ico" />
    <Property Id="ARPNOMODIFY" Value="1" />
    <Property Id="MSIINSTALLPERUSER" Value="1" />
    <Property Id="DefaultUIFont" Value="Body" />
    <Property Id="PortReleaseTag" Value="$(xml_esc "$app_version")" />
    <!-- A repair or manual upgrade has no updater to supply a custom path. -->
    <Property Id="INSTALLFOLDER">
      <RegistrySearch Id="PreviousInstall" Root="HKCU" Key="$(xml_esc "$reg_key")"
                      Name="InstallLocation" Type="raw" />
    </Property>
EOF

if [[ -n $help_url ]]; then
  printf '    <Property Id="ARPHELPLINK" Value="%s" />\n' "$(xml_esc "$help_url")" >> "$wxs"
fi

cat >> "$wxs" <<EOF

    <Directory Id="TARGETDIR" Name="SourceDir">
      <Directory Id="LocalAppDataFolder">
        <Directory Id="ProgramsDir" Name="Programs">
          <Directory Id="INSTALLFOLDER" Name="$(msi_name "$install_folder")">
EOF

emit_dir_tree "." "            "

cat >> "$wxs" <<EOF
          </Directory>
        </Directory>
      </Directory>
      <Directory Id="ProgramMenuFolder">
        <Directory Id="AppMenuDir" Name="$(msi_name "$short_name")" />
      </Directory>
      <Directory Id="DesktopFolder" />
    </Directory>

EOF

# Emit file components per directory
emit_dir_components() {
  local d=$1
  local dir_id=${dir_id_map[$d]}
  local f base cid fid guid reg_name src_abs
  printf '    <DirectoryRef Id="%s">\n' "$dir_id" >> "$wxs"
  while IFS= read -r f; do
    [[ -z $f ]] && continue
    base=$(basename "$f")
    cid=$(make_id "CMP" "$f")
    fid=$(make_id "FIL" "$f")
    guid=$(det_guid "${upgrade_code}:file:${f}")
    reg_name=$(make_id "f" "$f")
    src_abs="${stage_dir}/${f}"
    comp_ids+=("$cid")
    cat >> "$wxs" <<EOF
      <Component Id="${cid}" Guid="${guid}">
        <RegistryValue Root="HKCU" Key="$(xml_esc "$reg_key")\\Files" Name="${reg_name}" Type="integer" Value="1" KeyPath="yes" />
        <File Id="${fid}" Name="$(msi_name "$base")" Source="$(xml_esc "$src_abs")" />
EOF
    if [[ $f == "$launcher_exe" ]]; then
      launcher_id=$fid
      # Register the launcher with the Windows shell for this user.
      cat >> "$wxs" <<EOF
        <RegistryValue Root="HKCU" Key="Software\\Microsoft\\Windows\\CurrentVersion\\App Paths\\$(xml_esc "$base")" Type="string" Value="[#$fid]" />
EOF
    fi
    echo '      </Component>' >> "$wxs"
  done <<< "${dir_files[$d]:-}"

  if [[ $d == "." ]]; then
    comp_ids+=("CMP_CleanupRoot")
    cat >> "$wxs" <<EOF
      <Component Id="CMP_CleanupRoot" Guid="${cleanup_guid}">
        <RegistryValue Root="HKCU" Key="$(xml_esc "$reg_key")" Name="InstallLocation" Type="string" Value="[INSTALLFOLDER]" KeyPath="yes" />
        <RegistryValue Root="HKCU" Key="$(xml_esc "$reg_key")" Name="InstalledTag" Type="string" Value="[PortReleaseTag]" />
        <RemoveFolder Id="RemInstallDir" On="uninstall" />
      </Component>
EOF
  elif [[ $d == "bin" ]]; then
    comp_ids+=("CMP_CleanupBin")
    cat >> "$wxs" <<EOF
      <Component Id="CMP_CleanupBin" Guid="${bin_cleanup_guid}">
        <RegistryValue Root="HKCU" Key="$(xml_esc "$reg_key")" Name="BinDir" Type="integer" Value="1" KeyPath="yes" />
        <RemoveFolder Id="RemBinDir" On="uninstall" />
      </Component>
EOF
  else
    local rcid=$(make_id "RMDIR" "$d")
    local rguid=$(det_guid "${upgrade_code}:rmdir:${d}")
    local rfid=$(make_id "RF" "$d")
    comp_ids+=("$rcid")
    cat >> "$wxs" <<EOF
      <Component Id="${rcid}" Guid="${rguid}">
        <RegistryValue Root="HKCU" Key="$(xml_esc "$reg_key")\\Dirs" Name="${rfid}" Type="integer" Value="1" KeyPath="yes" />
        <RemoveFolder Id="${rfid}" On="uninstall" />
      </Component>
EOF
  fi
  printf '    </DirectoryRef>\n\n' >> "$wxs"
}

emit_dir_components "."
for d in "${all_dirs[@]}"; do
  emit_dir_components "$d"
done

if [[ -z $launcher_id ]]; then
  echo "build-msi.sh: launcher '$launcher_exe' missing from $stage_dir" >&2
  exit 1
fi

# Resolve the installed file through MSI and let the shell use its embedded
# icon. The standalone .ico above is only for Add/Remove Programs.
cat >> "$wxs" <<EOF
    <DirectoryRef Id="AppMenuDir">
      <Component Id="CMP_StartMenuShortcuts" Guid="${sm_guid}">
        <CreateFolder />
        <Shortcut Id="SC_App"
                  Name="$(msi_name "$short_name")"
                  Description="$(xml_esc "$product_name")"
                  Target="[#$launcher_id]"
                  WorkingDirectory="INSTALLFOLDER" />
        <Shortcut Id="SC_Setup"
                  Name="$(msi_name "$short_name Setup")"
                  Description="Configure $(xml_esc "$short_name")"
                  Target="[#$launcher_id]"
                  Arguments="--setup"
                  WorkingDirectory="INSTALLFOLDER" />
        <RemoveFolder Id="RemAppMenuDir" On="uninstall" />
        <RegistryValue Root="HKCU" Key="$(xml_esc "$reg_key")" Name="StartMenuShortcuts" Type="integer" Value="1" KeyPath="yes" />
      </Component>
    </DirectoryRef>

    <!-- The Desktop belongs to the user. Only place a link there, so
         uninstall never tries to remove an empty or redirected Desktop. -->
    <DirectoryRef Id="INSTALLFOLDER">
      <Component Id="CMP_DesktopShortcut" Guid="${desk_guid}">
        <Shortcut Id="SC_Desktop"
                  Directory="DesktopFolder"
                  Name="$(msi_name "$short_name")"
                  Description="$(xml_esc "$product_name")"
                  Target="[#$launcher_id]"
                  WorkingDirectory="INSTALLFOLDER" />
        <RegistryValue Root="HKCU" Key="$(xml_esc "$reg_key")" Name="DesktopShortcut" Type="integer" Value="1" KeyPath="yes" />
      </Component>
    </DirectoryRef>

    <Feature Id="MainFeature" Title="$(xml_esc "$short_name")" Level="1">
EOF

for cid in "${comp_ids[@]}"; do
  printf '      <ComponentRef Id="%s" />\n' "$cid" >> "$wxs"
done

cat >> "$wxs" <<EOF
      <ComponentRef Id="CMP_StartMenuShortcuts" />
      <ComponentRef Id="CMP_DesktopShortcut" />
    </Feature>

    <!-- UI only. Start the installed launcher and let the installer exit immediately. -->
    <CustomAction Id="LaunchApp" FileKey="$launcher_id" ExeCommand="" Impersonate="yes" Return="asyncNoWait" />
  </Product>
</Wix>
EOF

wixl --arch x64 -o "$out_file" "$wxs"

# wixl 0.101 has no Dialog support. Import native MSI tables with msitools.
# Sequence -1 runs only on success. Keep maintenance and updater runs quiet.
write_table() {
  tr '|' '\t' > "$work_dir/$1.idt"
}

write_table TextStyle <<'EOF'
TextStyle|FaceName|Size|Color|StyleBits
s72|s32|i2|I4|I2
TextStyle|TextStyle
Body|Segoe UI|9||0
Heading|Segoe UI|14||1
EOF

write_table Dialog <<EOF
Dialog|HCentering|VCentering|Width|Height|Attributes|Title|Control_First|Control_Default|Control_Cancel
s72|i2|i2|i2|i2|I4|L128|s50|S50|S50
Dialog|Dialog
InstallComplete|50|50|316|116|7|$short_name Setup|Launch|Launch|Close
EOF

write_table Control <<EOF
Dialog_|Control|Type|X|Y|Width|Height|Attributes|Property|Text|Control_Next|Help
s72|s50|s20|i2|i2|i2|i2|I4|S50|L0|S50|L50
Control|Dialog_|Control
InstallComplete|Logo|Icon|16|16|36|36|6291457||SetupIcon||
InstallComplete|Heading|Text|65|14|239|22|3||{\Heading}$short_name is installed||
InstallComplete|Shortcuts|Text|65|39|239|25|3||Find it on your desktop or in the Start menu.||
InstallComplete|Divider|Line|0|65|316|1|1||||
InstallComplete|Launch|PushButton|122|77|104|26|3||&Launch $short_name|Close|
InstallComplete|Close|PushButton|232|77|69|26|3||&Close|Launch|
EOF

write_table ControlEvent <<'EOF'
Dialog_|Control_|Event|Argument|Condition|Ordering
s72|s50|s50|s255|S255|I2
ControlEvent|Dialog_|Control_|Event|Argument|Condition
InstallComplete|Launch|DoAction|LaunchApp|1|1
InstallComplete|Launch|EndDialog|Return|1|2
InstallComplete|Close|EndDialog|Return|1|1
EOF

msibuild "$out_file" -i "$work_dir/TextStyle.idt" -i "$work_dir/Dialog.idt" \
  -i "$work_dir/Control.idt" -i "$work_dir/ControlEvent.idt" \
  -q "INSERT INTO \`InstallUISequence\` (\`Action\`, \`Condition\`, \`Sequence\`)
      VALUES ('InstallComplete', 'UILevel = 5 AND NOT Installed AND NOT REMOVE AND NOT REINSTALL', -1)"

# Stamp MSI File versions on .exe files so major upgrades always replace them cleanly.
msiinfo export "$out_file" File |
  awk -F '\t' -v OFS='\t' -v version="$msi_ver.0" 'NR > 3 && tolower($3) ~ /\.exe$/ { $5 = version } { print }' > "$work_dir/File.idt"
msibuild "$out_file" -i "$work_dir/File.idt"

# Retire legacy NSIS uninstallers, launcher backups, and superseded bin/ executables during install.
if msiinfo tables "$out_file" | grep -qx "RemoveFile"; then
  msiinfo export "$out_file" RemoveFile > "$work_dir/RemoveFile.idt"
else
  {
    printf 'FileKey\tComponent_\tFileName\tDirProperty\tInstallMode\r\n'
    printf 's72\ts72\tL255\ts72\ti2\r\n'
    printf 'RemoveFile\tFileKey\r\n'
  } > "$work_dir/RemoveFile.idt"
fi
printf '%s\t%s\t%s\t%s\t1\r\n' \
  LegacyUninstall CMP_CleanupRoot Uninstall.exe INSTALLFOLDER \
  LegacyLauncher CMP_CleanupRoot "$launcher_exe.old" INSTALLFOLDER \
  LegacyShortcut CMP_StartMenuShortcuts "Uninstall $short_name.lnk" AppMenuDir >> "$work_dir/RemoveFile.idt"
for name in "${obsolete_bin[@]}"; do
  if [[ ! $name =~ ^[a-zA-Z0-9._-]+\.(exe|dll|ps1)$ || -e "$stage_dir/bin/$name" ]]; then
    echo "build-msi.sh: invalid obsolete bin file: $name" >&2
    exit 2
  fi
  if [[ -n ${dir_id_map[bin]:-} ]]; then
    printf '%s\tCMP_CleanupBin\t%s\t%s\t1\r\n' "$(make_id LegacyBin "$name")" "$name" "${dir_id_map[bin]}" \
      >> "$work_dir/RemoveFile.idt"
  fi
done
msibuild "$out_file" -i "$work_dir/RemoveFile.idt"

# Check the compiled MSI, since wixl can silently ignore WiX attributes.
# Allow only the installed EXE (18), asynchronous (128), no wait (64).
msiinfo export "$out_file" CustomAction | tr -d '\r' | awk -F '\t' -v id="$launcher_id" '
  NR == 4 && $1 == "LaunchApp" && $2 == 210 && $3 == id && $4 == "" && $5 == "" { ok = 1 }
  END { exit !(ok && NR == 4) }
' || { echo "build-msi.sh: unexpected launcher action" >&2; exit 1; }
for sequence in InstallExecuteSequence InstallUISequence AdminExecuteSequence AdminUISequence AdvtExecuteSequence; do
  msiinfo export "$out_file" "$sequence" | awk -F '\t' '$1 == "LaunchApp" { exit 1 }' ||
    { echo "build-msi.sh: LaunchApp must never run from $sequence" >&2; exit 1; }
done

msiinfo export "$out_file" Shortcut | awk -F '\t' -v target="[#$launcher_id]" -v name="$short_name" '
  $5 == target && $9 == "" && $12 == "INSTALLFOLDER" {
    if (!sub(/^[^ |]+\|/, "", $3) && index($3, " ")) next
    if ($2 == "DesktopFolder" && $3 == name && $6 == "") desktop++
    if ($2 == "AppMenuDir" && $3 == name && $6 == "") app++
    if ($2 == "AppMenuDir" && $3 == name " Setup" && $6 == "--setup") setup++
  }
  END { exit !(desktop == 1 && app == 1 && setup == 1) }
' || { echo "build-msi.sh: invalid Desktop or Start menu shortcuts" >&2; exit 1; }

msiinfo export "$out_file" InstallExecuteSequence | awk -F '\t' '
  $1 == "InstallFiles" { files = $3 + 0 }
  $1 == "CreateShortcuts" { shortcuts = $3 + 0 }
  $1 == "InstallExecute" { execute = $3 + 0 }
  $1 == "RemoveExistingProducts" { remove = $3 + 0 }
  $1 == "InstallFinalize" { finalize = $3 + 0 }
  END { exit !(files && files < shortcuts && shortcuts < execute && execute < remove && remove < finalize) }
' || { echo "build-msi.sh: incorrect shortcut or upgrade sequence" >&2; exit 1; }
