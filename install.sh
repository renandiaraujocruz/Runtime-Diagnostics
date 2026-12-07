#!/usr/bin/env bash
# Installs the runtime-diagnostics skill on Linux, macOS or Git Bash (Windows). Idempotent.
#
#  - links the skill into ~/.agents/skills (GitHub Copilot and open standard) and ~/.claude/skills (Claude
#    Code). Copilot also reads ~/.copilot/skills, so the skill is never linked there (it would show up twice);
#  - checks jq, curl, jbang/Java (database MCP), the credential store, pwsh (statistics) and Python 3;
#  - builds the read-only database MCP (scripts/mcp/DbMcp.java) once, so the first client start is fast;
#  - installs mcp-grafana at a pinned version, verifying the published SHA-256, and registers it as MCP "grafana"
#    through scripts/mcp/launch.sh, which reads the token from the credential store;
#  - does not register databases: use ./connection.sh add ... for each server.
#
# Variables (all optional):
#   GRAFANA_URL                    Grafana URL (without it the Grafana MCP is not registered)
#   GRAFANA_SERVICE_ACCOUNT_TOKEN  service account token: stored in the credential store when given
#   SET_GRAFANA_TOKEN=1            asks for the token (no echo) and stores it in the credential store
#   MCP_GRAFANA_VERSION            mcp-grafana version (default 2.3.0)
#   BIN_DIR                        where binaries go (default ~/.local/bin)
#   INSTALL_JBANG=1                installs jbang with the official installer when missing
#   CLIENTS                        claude,copilot (default: both)
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/mcp/common.sh
source "$here/scripts/mcp/common.sh"

version="${MCP_GRAFANA_VERSION:-2.3.0}"
bin_dir="${BIN_DIR:-$HOME/.local/bin}"
warn() { echo "WARNING: $*" >&2; }
mkdir -p "$bin_dir" "$CONFIG_DIR"

# 1. Dependencies
for p in jq curl; do command -v "$p" >/dev/null || { echo "ERROR: $p is required" >&2; exit 1; }; done
if ! command -v jbang >/dev/null; then
    if [ "${INSTALL_JBANG:-0}" = 1 ]; then
        curl -Ls https://sh.jbang.dev | bash -s - app setup
        export PATH="$HOME/.jbang/bin:$PATH"
    else
        warn "jbang not found: needed for database connections. Run with INSTALL_JBANG=1 or see https://www.jbang.dev (it downloads Java 17+ when missing)."
    fi
fi
[ "$(secret_backend)" != none ] || warn "no credential store (Linux: install libsecret-tools and a Secret Service such as GNOME Keyring); database passwords and the Grafana token are kept there."
if command -v jbang >/dev/null; then
    jbang build --quiet "$here/scripts/mcp/DbMcp.java" >/dev/null 2>&1 && echo "database MCP built" || warn "could not build scripts/mcp/DbMcp.java (network or Maven proxy?); it will be built on first use."
fi
[ ! -d "$CONFIG_DIR/connections" ] || warn "$CONFIG_DIR/connections holds connections of an older version (passwords in files): add them again with connection.sh add, then delete that folder and the old db-* MCP entries."
command -v pwsh >/dev/null || warn "pwsh (PowerShell 7) not found: needed only for scripts/correlation.ps1."
command -v python3 >/dev/null || command -v python >/dev/null || warn "Python 3 not found: needed for scripts/thread_dump_summary.py (alternative: scripts/thread-dump.sh)."

# 2. mcp-grafana
case "$(uname -s)" in
    Linux) os=Linux; ext=tar.gz;; Darwin) os=Darwin; ext=tar.gz;; MINGW*|MSYS*|CYGWIN*) os=Windows; ext=zip;;
    *) echo "ERROR: unsupported system" >&2; exit 1;;
esac
case "$(uname -m)" in x86_64|amd64) arch=x86_64;; arm64|aarch64) arch=arm64;; *) echo "ERROR: unsupported architecture" >&2; exit 1;; esac
exe="$bin_dir/mcp-grafana$([ $os = Windows ] && echo .exe)"
marker="$bin_dir/.mcp-grafana-version"   # installed version (does not depend on running the binary)
if [ -f "$exe" ] && [ "$(cat "$marker" 2>/dev/null)" = "$version" ]; then
    echo "mcp-grafana $version already installed"
else
    tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
    base="https://github.com/grafana/mcp-grafana/releases/download/v$version"; package="mcp-grafana_${os}_${arch}.$ext"
    curl_opts=(-fsSL); on_windows && curl_opts+=(--ssl-no-revoke)
    curl "${curl_opts[@]}" -o "$tmp/$package" "$base/$package"
    curl "${curl_opts[@]}" -o "$tmp/sums" "$base/mcp-grafana_${version}_checksums.txt"
    expected=$(awk -v p="$package" '$2 == p {print $1}' "$tmp/sums")
    got=$( (sha256sum "$tmp/$package" 2>/dev/null || shasum -a 256 "$tmp/$package") | cut -d' ' -f1)
    [ -n "$expected" ] && [ "$expected" = "$got" ] || { echo "ERROR: checksum of $package does not match" >&2; exit 1; }
    if [ $ext = zip ]; then unzip -qo "$tmp/$package" -d "$tmp/x"; else mkdir -p "$tmp/x"; tar -xzf "$tmp/$package" -C "$tmp/x"; fi
    # On Windows a running executable is locked: an AI client may have the Grafana MCP open
    if cp "$(find "$tmp/x" -type f -name 'mcp-grafana*' ! -name '*.md' | head -1)" "$exe" 2>/dev/null; then
        chmod +x "$exe"; echo "$version" > "$marker"
        echo "mcp-grafana $version installed at $exe"
    else
        warn "could not replace $exe (in use by a running client?); kept the current binary. Close the AI clients and run the installer again."
    fi
fi
case ":$PATH:" in *":$bin_dir:"*) ;; *) warn "$bin_dir is not in PATH; add it to your shell profile.";; esac

if [ -n "${GRAFANA_URL:-}" ]; then
    if [ "${SET_GRAFANA_TOKEN:-0}" = 1 ] && [ -z "${GRAFANA_SERVICE_ACCOUNT_TOKEN:-}" ]; then
        read -r -s -p "Grafana service account token: " GRAFANA_SERVICE_ACCOUNT_TOKEN; echo
    fi
    if [ -n "${GRAFANA_SERVICE_ACCOUNT_TOKEN:-}" ]; then
        printf '%s' "$GRAFANA_SERVICE_ACCOUNT_TOKEN" | secret_set grafana grafana && echo "Grafana token stored in the credential store ($SKILL_NAME:grafana); remove it from your shell profile."
    fi
    secret_exists grafana || warn "no Grafana token in the credential store: run again with SET_GRAFANA_TOKEN=1."
    spec=$(launch_spec grafana "$(native_path "$exe")" --transport stdio | jq -c --arg u "$GRAFANA_URL" '. + {env:{GRAFANA_URL:$u}}')
    register_mcp grafana "$spec"
else
    warn "GRAFANA_URL not set: Grafana MCP not registered."
fi

# 3. Skill in ~/.agents/skills (GitHub Copilot and open standard) and ~/.claude/skills (Claude Code).
#    Copilot reads ~/.copilot/skills and ~/.agents/skills: a link in ~/.copilot/skills would duplicate the skill.
real=$(cd "$here" && pwd -P)
for dir in "$HOME/.agents/skills" "$HOME/.claude/skills"; do
    link="$dir/$SKILL_NAME"
    [ "$(cd "$dir" 2>/dev/null && pwd -P)/$SKILL_NAME" = "$real" ] && continue   # the skill already lives here
    if [ -e "$link" ] || [ -L "$link" ]; then
        [ "$(cd "$link" && pwd -P)" = "$real" ] || warn "$link already exists and points elsewhere; left as is."
        continue
    fi
    mkdir -p "$dir"
    if on_windows; then cmd //c mklink //J "$(cygpath -w "$link")" "$(cygpath -w "$here")" >/dev/null; else ln -s "$here" "$link"; fi
    echo "Skill linked at $link"
done
stale="$HOME/.copilot/skills/$SKILL_NAME"
if [ -L "$stale" ] && [ "$(cd "$stale" && pwd -P)" = "$real" ]; then
    if on_windows; then cmd //c rmdir "$(cygpath -w "$stale")" >/dev/null; else rm "$stale"; fi
    echo "Removed $stale (it duplicated the skill in Copilot)"
fi

# 4. Executable scripts and line endings (CRLF breaks bash)
chmod +x "$here"/*.sh "$here"/scripts/*.sh "$here"/scripts/*.py "$here"/scripts/mcp/*.sh "$here"/scripts/remote/run.sh 2>/dev/null || true
if grep -l $'\r' "$here"/*.sh "$here"/scripts/*.sh "$here"/scripts/*.py "$here"/scripts/mcp/*.sh "$here"/scripts/remote/*.sh >/dev/null 2>&1; then
    warn "some scripts have CRLF; run: git -C \"$here\" add --renormalize . (.gitattributes pins LF)"
fi

echo
echo "Done. Next steps:"
echo "  1. Register databases:  $here/connection.sh add --type db2 --name app-prod --host ... --port ... --user ... --databases DB1,DB2"
echo "  2. Check it:  $here/connection.sh test app-prod   and restart Claude Code / VS Code to load the MCPs."
echo "  3. Ask for the diagnosis as usual (e.g. \"application X has been slow since yesterday\")."
