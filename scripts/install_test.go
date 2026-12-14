package scripts

import (
	"archive/tar"
	"archive/zip"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestUnixInstallerConfiguresShellPath(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Unix installer")
	}
	for _, tc := range []struct {
		name, shell string
		configs     []string
	}{
		{"bash", "bash", []string{".bashrc", ".profile"}},
		{"zsh", "zsh", []string{"zdot/.zshrc"}},
		{"fish", "fish", []string{"config/fish/config.fish"}},
		{"sh", "sh", []string{".profile"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			home := filepath.Join(t.TempDir(), "home with spaces")
			fixture := t.TempDir()
			bin := filepath.Join(fixture, "bin")
			if err := os.MkdirAll(home, 0o700); err != nil {
				t.Fatal(err)
			}
			if err := os.MkdirAll(bin, 0o700); err != nil {
				t.Fatal(err)
			}
			if tc.shell == "bash" {
				if err := os.WriteFile(filepath.Join(home, ".profile"), []byte("# existing profile\n"), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			writeUnixFixture(t, fixture)
			curl := `#!/bin/sh
while [ "$#" -gt 0 ]; do
  case "$1" in
    --output) dest=$2; shift 2 ;;
    *) url=$1; shift ;;
  esac
done
case "$url" in *_sum.txt) cp "$FIXTURE/checksum" "$dest" ;; *) cp "$FIXTURE/archive" "$dest" ;; esac
`
			if err := os.WriteFile(filepath.Join(bin, "curl"), []byte(curl), 0o700); err != nil {
				t.Fatal(err)
			}
			environment := []string{
				"HOME=" + home, "SHELL=/bin/" + tc.shell, "PATH=" + bin + ":/usr/bin:/bin:/usr/sbin:/sbin",
				"FIXTURE=" + fixture, "ZDOTDIR=" + filepath.Join(home, "zdot"),
				"XDG_CONFIG_HOME=" + filepath.Join(home, "config"), "TERM=dumb",
			}
			for i := 0; i < 2; i++ {
				command := exec.Command("sh", "install.sh")
				command.Env = environment
				if output, err := command.CombinedOutput(); err != nil {
					t.Fatalf("installer failed: %v: %s", err, output)
				}
			}
			if tc.shell == "bash" {
				command := exec.Command("bash", "-c", `sh install.sh; status=$?; exit "$status"`)
				command.Env = append(environment, "SHELL=/bin/zsh")
				if output, err := command.CombinedOutput(); err != nil {
					t.Fatalf("installer failed when invoked from bash: %v: %s", err, output)
				}
				if _, err := os.Stat(filepath.Join(home, "zdot/.zshrc")); !os.IsNotExist(err) {
					t.Fatalf("installer used the login shell instead of its bash parent: %v", err)
				}
			}
			for _, name := range tc.configs {
				content, err := os.ReadFile(filepath.Join(home, name))
				if err != nil {
					t.Fatal(err)
				}
				if count := strings.Count(string(content), "# x-cmd PATH"); count != 1 {
					t.Fatalf("%s contains %d PATH blocks: %s", name, count, content)
				}
			}
			if tc.shell == "bash" {
				if _, err := os.Stat(filepath.Join(home, ".bash_profile")); !os.IsNotExist(err) {
					t.Fatalf("installer should preserve .profile as the login startup file: %v", err)
				}
				command := exec.Command("bash", "--noprofile", "--norc", "-c", `. "$HOME/.profile"; . "$HOME/.profile"; printf '%s\n' "$PATH"`)
				command.Env = environment
				output, err := command.CombinedOutput()
				if err != nil || strings.Count(string(output), filepath.Join(home, ".local/x-cmd")) != 1 {
					t.Fatalf("login profile did not add the installation directory exactly once: %v: %s", err, output)
				}
			}
			shell, err := exec.LookPath(tc.shell)
			if err != nil {
				t.Logf("%s is unavailable; startup execution skipped", tc.shell)
				return
			}
			var args []string
			switch tc.shell {
			case "bash":
				args = []string{"--rcfile", filepath.Join(home, ".bashrc"), "-i", "-c", "command -v x-cmd"}
			case "zsh", "fish":
				args = []string{"-i", "-c", "command -v x-cmd"}
			default:
				args = []string{"-c", `. "$HOME/.profile"; command -v x-cmd`}
			}
			command := exec.Command(shell, args...)
			command.Env = environment
			output, err := command.CombinedOutput()
			if err != nil || !strings.Contains(string(output), filepath.Join(home, ".local/x-cmd/x-cmd")) {
				t.Fatalf("shell cannot find installed binary: %v: %s", err, output)
			}
		})
	}
}

func writeUnixFixture(t *testing.T, dir string) {
	t.Helper()
	var archive bytes.Buffer
	compressed := gzip.NewWriter(&archive)
	tarWriter := tar.NewWriter(compressed)
	content := []byte("#!/bin/sh\nexit 0\n")
	if err := tarWriter.WriteHeader(&tar.Header{Name: "x-cmd", Mode: 0o755, Size: int64(len(content))}); err != nil {
		t.Fatal(err)
	}
	if _, err := tarWriter.Write(content); err != nil {
		t.Fatal(err)
	}
	if err := tarWriter.Close(); err != nil {
		t.Fatal(err)
	}
	if err := compressed.Close(); err != nil {
		t.Fatal(err)
	}
	asset := fmt.Sprintf("x-cmd_%s_%s.tar.gz", runtime.GOOS, runtime.GOARCH)
	writeFixture(t, dir, archive.Bytes(), asset)
}

func writeFixture(t *testing.T, dir string, archive []byte, asset string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, "archive"), archive, 0o600); err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256(archive)
	if err := os.WriteFile(filepath.Join(dir, "checksum"), []byte(fmt.Sprintf("%x  %s\n", sum, asset)), 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestPowerShellInstallerConfiguresProfile(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("test requires an isolated HOME")
	}
	pwsh, err := exec.LookPath("pwsh")
	if err != nil {
		t.Skip("PowerShell is not installed")
	}
	home, fixture := t.TempDir(), t.TempDir()
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(t.TempDir(), "host-config"))
	var archive bytes.Buffer
	zipWriter := zip.NewWriter(&archive)
	entry, err := zipWriter.Create("x-cmd.exe")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := entry.Write([]byte("test executable")); err != nil {
		t.Fatal(err)
	}
	if err := zipWriter.Close(); err != nil {
		t.Fatal(err)
	}
	writeFixture(t, fixture, archive.Bytes(), "x-cmd_windows_"+runtime.GOARCH+".zip")
	script, err := filepath.Abs("install.ps1")
	if err != nil {
		t.Fatal(err)
	}
	environment := append(os.Environ(), "HOME="+home, "XDG_CONFIG_HOME="+filepath.Join(home, ".config"), "LOCALAPPDATA="+home, "FIXTURE="+fixture, "INSTALL_SCRIPT="+script)
	probe := exec.Command(pwsh, "-NoProfile", "-Command", "$PROFILE.CurrentUserAllHosts")
	probe.Env = environment
	profileOutput, err := probe.Output()
	if err != nil {
		t.Fatal(err)
	}
	profile := strings.TrimSpace(string(profileOutput))
	if !strings.HasPrefix(profile, home+string(os.PathSeparator)) {
		t.Fatalf("PowerShell profile is not isolated: %s", profile)
	}
	command := exec.Command(pwsh, "-NoProfile", "-Command", `
function Invoke-WebRequest {
    param($Uri, $OutFile)
    if ($Uri -like '*_sum.txt') { Copy-Item "$env:FIXTURE/checksum" $OutFile }
    else { Copy-Item "$env:FIXTURE/archive" $OutFile }
}
$originalPath = $env:Path
& $env:INSTALL_SCRIPT
& $env:INSTALL_SCRIPT
if ($env:Path -cne $originalPath) { throw 'Installer changed the current PATH' }
. $PROFILE.CurrentUserAllHosts
. $PROFILE.CurrentUserAllHosts
if (@($env:Path -split ';' | Where-Object { $_ -ieq "$env:LOCALAPPDATA\x-cmd" }).Count -ne 1) {
    throw 'Profile did not add the installation directory exactly once'
}
`)
	command.Env = environment
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("PowerShell installer failed: %v: %s", err, output)
	}
	content, err := os.ReadFile(profile)
	if err != nil {
		t.Fatal(err)
	}
	if count := strings.Count(string(content), "# x-cmd PATH"); count != 1 {
		t.Fatalf("profile contains %d PATH blocks: %s", count, content)
	}
}
