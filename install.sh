#!/usr/bin/env bash
set -euo pipefail

# Default configuration for dev-x installation.
DEV_X_REPO="${DEV_X_REPO:-djn24/dev-x}"
DEV_X_REF="${DEV_X_REF:-main}"
LOCAL_BIN="${HOME}/.local/bin"
DEV_X_SHARE="${HOME}/.local/share/dev-x"
NVIM_CONFIG_DIR="${HOME}/.config/nvim"
GEMINI_CONFIG_DIR="${HOME}/.gemini"

# Runtime flags and enabled language selections.
OPT_UPDATE=0
OPT_DOTFILES=1
OPT_NERD_FONT=0
OPT_NERD_FONT_SET=0
LANG_PYTHON=0
LANG_TS=0
LANG_GO=0
LANG_CPP=0

# Architecture-specific release names populated by detect_arch.
NVIM_ARCH=""
STYLUA_ARCH=""
TS_ARCH=""
CLANGD_PREBUILT_SUPPORTED=0

# Temporary workspace cleaned up automatically on exit.
TMP_DIR=""
CONFIG_SOURCE_DIR=""

main() {
	parse_args "$@"
	detect_arch
	ensure_prerequisites

	TMP_DIR="$(mktemp -d)"
	trap cleanup EXIT

	mkdir -p "${LOCAL_BIN}" "${DEV_X_SHARE}" "${NVIM_CONFIG_DIR}"
	export PATH="${LOCAL_BIN}:${PATH}"

	resolve_config_source
	merge_existing_langs
	write_langs_file
	install_configs

	if [ "${OPT_DOTFILES}" -eq 1 ]; then
		configure_shell_and_git
	fi

	run_parallel_installs
	bootstrap_neovim
	print_summary
}

# Parse command-line flags and language profile arguments.
parse_args() {
	local want_all=0
	local want_auto=0

	while [ $# -gt 0 ]; do
		case "$1" in
			python|py)
				LANG_PYTHON=1
				;;
			ts|js|typescript|javascript)
				LANG_TS=1
				;;
			go|golang)
				LANG_GO=1
				;;
			cpp|c|c++)
				LANG_CPP=1
				;;
			all)
				want_all=1
				;;
			auto)
				want_auto=1
				;;
			--update)
				OPT_UPDATE=1
				;;
			--no-dotfiles)
				OPT_DOTFILES=0
				;;
			--nerd-font)
				OPT_NERD_FONT=1
				OPT_NERD_FONT_SET=1
				;;
			--no-nerd-font)
				OPT_NERD_FONT=0
				OPT_NERD_FONT_SET=1
				;;
			--ref)
				shift
				if [ $# -eq 0 ]; then
					die "Missing value for --ref."
				fi
				DEV_X_REF="$1"
				;;
			-h|--help)
				print_help
				exit 0
				;;
			*)
				echo "Error: Unknown argument '$1'." >&2
				echo "" >&2
				print_help >&2
				exit 1
				;;
		esac
		shift
	done

	if [ "${want_all}" -eq 1 ]; then
		LANG_PYTHON=1
		LANG_TS=1
		LANG_GO=1
		LANG_CPP=1
	fi

	if [ "${want_auto}" -eq 1 ]; then
		detect_auto_langs
	fi
}

# Print command-line usage and available language profiles.
print_help() {
	cat <<'EOF'
Usage: install.sh [options] [languages...]

Install personal Neovim and terminal preferences without installing compilers
or heavyweight toolchains. Defaults to a fast base setup with plain ASCII icons;
pass language names to add language-specific LSPs, formatters, and Tree-sitter
parsers.

Languages:
  python (py)              pyright, black, isort, and python parser.
  ts (js, typescript)      typescript-language-server, typescript, and JS/TS/TSX parsers.
  go (golang)              gopls and Go parsers.
  cpp (c, c++)             clangd, clang-format, lldb-dap, nvim-dap, and C++/CMake parsers.
  auto                     Enable languages matching runtimes detected on PATH.
  all                      Enable all language profiles above.

Options:
  --nerd-font              Enable Nerd Font icons in Neovim (off by default).
  --no-nerd-font           Disable Nerd Font icons and use plain ASCII icons (default).
  --update                 Re-install or upgrade already-installed tools and plugins.
  --no-dotfiles            Skip ~/.bash_aliases, ~/.bashrc PATH wiring, ~/.gemini/GEMINI.md, and git editor config.
  --ref <branch|tag>       Git ref to fetch configs from when piped via curl (default: main).
  -h, --help               Show this help message.

Examples:
  curl -fsSL https://raw.githubusercontent.com/djn24/dev-x/main/install.sh | bash
  curl -fsSL https://raw.githubusercontent.com/djn24/dev-x/main/install.sh | bash -s -- python ts
  curl -fsSL https://raw.githubusercontent.com/djn24/dev-x/main/install.sh | bash -s -- --nerd-font auto
EOF
}

# Auto-detect installed language runtimes on PATH.
detect_auto_langs() {
	if command -v python3 >/dev/null 2>&1; then
		LANG_PYTHON=1
	fi
	if command -v npm >/dev/null 2>&1; then
		LANG_TS=1
	fi
	if command -v go >/dev/null 2>&1; then
		LANG_GO=1
	fi
	if command -v clang++ >/dev/null 2>&1 || command -v g++ >/dev/null 2>&1 || command -v clangd >/dev/null 2>&1; then
		LANG_CPP=1
	fi
}

# Detect host OS and CPU architecture for prebuilt binary downloads.
detect_arch() {
	local os arch
	os="$(uname -s)"
	arch="$(uname -m)"

	if [ "${os}" != "Linux" ]; then
		die "Unsupported operating system '${os}'. This installer targets Linux."
	fi

	case "${arch}" in
		x86_64|amd64)
			NVIM_ARCH="x86_64"
			STYLUA_ARCH="x86_64"
			TS_ARCH="x64"
			CLANGD_PREBUILT_SUPPORTED=1
			;;
		aarch64|arm64)
			NVIM_ARCH="arm64"
			STYLUA_ARCH="aarch64"
			TS_ARCH="arm64"
			CLANGD_PREBUILT_SUPPORTED=0
			;;
		*)
			die "Unsupported architecture '${arch}'."
			;;
	esac
}

# Verify core utilities required by the installer exist.
ensure_prerequisites() {
	local missing=()
	local cmd
	for cmd in curl tar git; do
		if ! command -v "${cmd}" >/dev/null 2>&1; then
			missing+=("${cmd}")
		fi
	done

	if [ "${#missing[@]}" -gt 0 ]; then
		die "Missing required tools: ${missing[*]}. Install them and re-run."
	fi
}

# Resolve config directory locally when run from a checkout, or fetch the repo tarball once.
resolve_config_source() {
	local script_path="${BASH_SOURCE[0]:-}"
	if [ -n "${script_path}" ] && [ -f "${script_path}" ]; then
		local script_dir
		script_dir="$(cd "$(dirname "${script_path}")" && pwd)"
		if [ -f "${script_dir}/config/nvim/init.lua" ]; then
			CONFIG_SOURCE_DIR="${script_dir}/config"
			log_info "Using local config files from ${CONFIG_SOURCE_DIR}."
			return
		fi
	fi

	local archive_url="https://github.com/${DEV_X_REPO}/archive/${DEV_X_REF}.tar.gz"
	local extract_dir="${TMP_DIR}/repo"
	mkdir -p "${extract_dir}"
	log_info "Fetching dev-x config files (${DEV_X_REPO}@${DEV_X_REF})..."
	curl -fsSL "${archive_url}" | tar -xz --strip-components=1 -C "${extract_dir}"
	CONFIG_SOURCE_DIR="${extract_dir}/config"
}

# Preserve previously enabled languages so repeated runs are additive.
merge_existing_langs() {
	local langs_file="${NVIM_CONFIG_DIR}/dev_x_langs.lua"
	if [ ! -f "${langs_file}" ]; then
		return
	fi

	if grep -q 'python = true' "${langs_file}" 2>/dev/null; then
		LANG_PYTHON=1
	fi
	if grep -q 'ts = true' "${langs_file}" 2>/dev/null; then
		LANG_TS=1
	fi
	if grep -q 'go = true' "${langs_file}" 2>/dev/null; then
		LANG_GO=1
	fi
	if grep -q 'cpp = true' "${langs_file}" 2>/dev/null; then
		LANG_CPP=1
	fi
	if [ "${OPT_NERD_FONT_SET}" -eq 0 ] && grep -q 'nerd_font = true' "${langs_file}" 2>/dev/null; then
		OPT_NERD_FONT=1
	fi
}

# Write enabled language and UI profile flags for Neovim to read on startup.
write_langs_file() {
	local langs_file="${NVIM_CONFIG_DIR}/dev_x_langs.lua"
	cat >"${langs_file}" <<EOF
-- Enabled dev-x language and UI profiles (managed by install.sh).
return {
	cpp = $(bool_lua "${LANG_CPP}"),
	go = $(bool_lua "${LANG_GO}"),
	nerd_font = $(bool_lua "${OPT_NERD_FONT}"),
	python = $(bool_lua "${LANG_PYTHON}"),
	ts = $(bool_lua "${LANG_TS}"),
}
EOF
}

# Install Neovim, Antigravity/Gemini rules, and optional shell configuration files with non-destructive backups.
install_configs() {
	copy_with_backup "${CONFIG_SOURCE_DIR}/nvim/init.lua" "${NVIM_CONFIG_DIR}/init.lua"
	if [ "${OPT_DOTFILES}" -eq 1 ]; then
		copy_with_backup "${CONFIG_SOURCE_DIR}/bash_aliases" "${HOME}/.bash_aliases"
		copy_with_backup "${CONFIG_SOURCE_DIR}/gemini/GEMINI.md" "${GEMINI_CONFIG_DIR}/GEMINI.md"
	fi
}

# Wire ~/.local/bin into ~/.bashrc and configure git to use Neovim as its editor.
configure_shell_and_git() {
	local bashrc="${HOME}/.bashrc"
	local marker="# >>> dev-x >>>"

	touch "${bashrc}"
	if ! grep -Fq "${marker}" "${bashrc}"; then
		cat >>"${bashrc}" <<'EOF'

# >>> dev-x >>>
if [ -d "${HOME}/.local/bin" ]; then
	case ":${PATH}:" in
		*":${HOME}/.local/bin:"*) ;;
		*) export PATH="${HOME}/.local/bin:${PATH}" ;;
	esac
fi
if [ -f "${HOME}/.bash_aliases" ]; then
	. "${HOME}/.bash_aliases"
fi
# <<< dev-x <<<
EOF
		log_ok "Added ~/.local/bin PATH and ~/.bash_aliases wiring to ~/.bashrc."
	fi

	if command -v git >/dev/null 2>&1; then
		git config --global core.editor nvim
		log_ok "Configured git global core.editor to nvim."
	fi
}

# Run independent tool installations concurrently and report per-task results.
run_parallel_installs() {
	local pids=()
	local names=()
	local logs=()

	start_task pids names logs "neovim" install_neovim
	start_task pids names logs "stylua" install_stylua

	if any_extra_lang_enabled; then
		start_task pids names logs "tree-sitter" install_tree_sitter_cli
	fi

	start_task pids names logs "npm-tools" install_npm_tools

	if [ "${LANG_PYTHON}" -eq 1 ]; then
		start_task pids names logs "python-tools" install_python_tools
	fi
	if [ "${LANG_GO}" -eq 1 ]; then
		start_task pids names logs "gopls" install_gopls
	fi
	if [ "${LANG_CPP}" -eq 1 ]; then
		start_task pids names logs "cpp-tools" install_cpp_tools
	fi

	local failed=0
	local i
	for i in "${!pids[@]}"; do
		local status=0
		wait "${pids[$i]}" || status=$?
		if [ -s "${logs[$i]}" ]; then
			cat "${logs[$i]}"
		fi
		if [ "${status}" -ne 0 ]; then
			log_warn "Task '${names[$i]}' exited with status ${status}."
			if [ "${names[$i]}" = "neovim" ]; then
				failed=1
			fi
		fi
	done

	if [ "${failed}" -ne 0 ]; then
		die "Neovim installation failed."
	fi
}

# Launch a task function in a background subshell with isolated logging.
start_task() {
	local -n _pids="$1"
	local -n _names="$2"
	local -n _logs="$3"
	local name="$4"
	local fn="$5"
	local log_file="${TMP_DIR}/task_${name}.log"

	("${fn}") >"${log_file}" 2>&1 &
	_pids+=("$!")
	_names+=("${name}")
	_logs+=("${log_file}")
}

# Install latest stable Neovim tarball into ~/.local without requiring root access.
install_neovim() {
	if [ "${OPT_UPDATE}" -eq 0 ] && nvim_version_ok; then
		log_skip "Neovim $(nvim --version | head -n 1) already installed."
		return
	fi

	local url="https://github.com/neovim/neovim/releases/latest/download/nvim-linux-${NVIM_ARCH}.tar.gz"
	local staging="${TMP_DIR}/nvim_stage"
	local dest="${DEV_X_SHARE}/nvim"

	mkdir -p "${staging}"
	curl -fsSL "${url}" | tar -xz --strip-components=1 -C "${staging}"

	rm -rf "${dest}"
	mv "${staging}" "${dest}"
	ln -sf "${dest}/bin/nvim" "${LOCAL_BIN}/nvim"

	log_ok "Installed $("${LOCAL_BIN}/nvim" --version | head -n 1)."
}

# Check whether an installed nvim meets the minimum 0.11 version required by init.lua.
nvim_version_ok() {
	if ! command -v nvim >/dev/null 2>&1; then
		return 1
	fi
	local ver major minor
	ver="$(nvim --version 2>/dev/null | head -n 1 | sed -nE 's/^NVIM v([0-9]+)\.([0-9]+).*/\1 \2/p')"
	if [ -z "${ver}" ]; then
		return 1
	fi
	read -r major minor <<<"${ver}"
	if [ "${major}" -gt 0 ] || [ "${minor}" -ge 11 ]; then
		return 0
	fi
	return 1
}

# Install standalone prebuilt StyLua binary into ~/.local/bin.
install_stylua() {
	if [ "${OPT_UPDATE}" -eq 0 ] && command -v stylua >/dev/null 2>&1; then
		log_skip "stylua already installed."
		return
	fi

	local url="https://github.com/JohnnyMorganz/StyLua/releases/latest/download/stylua-linux-${STYLUA_ARCH}-musl.zip"
	local zip_file="${TMP_DIR}/stylua.zip"
	local out_dir="${TMP_DIR}/stylua_extract"

	mkdir -p "${out_dir}"
	curl -fsSL -o "${zip_file}" "${url}"
	extract_zip "${zip_file}" "${out_dir}"
	install -m 0755 "${out_dir}/stylua" "${LOCAL_BIN}/stylua"

	log_ok "Installed stylua."
}

# Install standalone prebuilt tree-sitter CLI binary into ~/.local/bin.
install_tree_sitter_cli() {
	if [ "${OPT_UPDATE}" -eq 0 ] && command -v tree-sitter >/dev/null 2>&1; then
		log_skip "tree-sitter CLI already installed."
		return
	fi

	local url="https://github.com/tree-sitter/tree-sitter/releases/latest/download/tree-sitter-linux-${TS_ARCH}.gz"
	curl -fsSL "${url}" | gzip -dc >"${LOCAL_BIN}/tree-sitter"
	chmod +x "${LOCAL_BIN}/tree-sitter"

	log_ok "Installed tree-sitter CLI."
}

# Batch-install requested npm language servers and formatters into ~/.local.
install_npm_tools() {
	local packages=()

	if [ "${OPT_UPDATE}" -eq 1 ] || ! command -v prettier >/dev/null 2>&1; then
		packages+=("prettier")
	fi
	if [ "${LANG_PYTHON}" -eq 1 ]; then
		if [ "${OPT_UPDATE}" -eq 1 ] || ! command -v pyright-langserver >/dev/null 2>&1; then
			packages+=("pyright")
		fi
	fi
	if [ "${LANG_TS}" -eq 1 ]; then
		if [ "${OPT_UPDATE}" -eq 1 ] || ! command -v tsc >/dev/null 2>&1; then
			packages+=("typescript")
		fi
		if [ "${OPT_UPDATE}" -eq 1 ] || ! command -v typescript-language-server >/dev/null 2>&1; then
			packages+=("typescript-language-server")
		fi
	fi

	if [ "${#packages[@]}" -eq 0 ]; then
		log_skip "Requested npm tools already installed."
		return
	fi

	if ! command -v npm >/dev/null 2>&1; then
		log_warn "npm not found; skipping npm tools (${packages[*]})."
		return
	fi

	npm install --no-fund --no-audit --loglevel=error --prefix "${HOME}/.local" -g "${packages[@]}"
	log_ok "Installed npm tools: ${packages[*]}."
}

# Install Python formatters (black and isort) using pipx or an isolated user venv.
install_python_tools() {
	local tools=()
	local tool
	for tool in black isort; do
		if [ "${OPT_UPDATE}" -eq 1 ] || ! command -v "${tool}" >/dev/null 2>&1; then
			tools+=("${tool}")
		fi
	done

	if [ "${#tools[@]}" -eq 0 ]; then
		log_skip "Python formatters (black, isort) already installed."
		return
	fi

	if command -v pipx >/dev/null 2>&1; then
		for tool in "${tools[@]}"; do
			if [ "${OPT_UPDATE}" -eq 1 ]; then
				pipx install --force "${tool}" >/dev/null
			else
				pipx install "${tool}" >/dev/null
			fi
		done
		log_ok "Installed Python tools via pipx: ${tools[*]}."
		return
	fi

	if ! command -v python3 >/dev/null 2>&1; then
		log_warn "python3 not found; skipping Python formatters (${tools[*]})."
		return
	fi

	local venv_dir="${DEV_X_SHARE}/pytools"
	if [ ! -x "${venv_dir}/bin/pip" ]; then
		python3 -m venv "${venv_dir}"
	fi
	"${venv_dir}/bin/pip" install --quiet --upgrade "${tools[@]}"
	for tool in "${tools[@]}"; do
		ln -sf "${venv_dir}/bin/${tool}" "${LOCAL_BIN}/${tool}"
	done
	log_ok "Installed Python tools in user venv: ${tools[*]}."
}

# Install gopls when Go is available on the system.
install_gopls() {
	if [ "${OPT_UPDATE}" -eq 0 ] && command -v gopls >/dev/null 2>&1; then
		log_skip "gopls already installed."
		return
	fi

	if ! command -v go >/dev/null 2>&1; then
		log_warn "go not found; skipping gopls."
		return
	fi

	go install golang.org/x/tools/gopls@latest

	local gopath_bin
	gopath_bin="$(go env GOPATH)/bin"
	if ! command -v gopls >/dev/null 2>&1 && [ -x "${gopath_bin}/gopls" ]; then
		ln -sf "${gopath_bin}/gopls" "${LOCAL_BIN}/gopls"
	fi
	log_ok "Installed gopls."
}

# Install missing C/C++ tools (clangd, clang-format, lldb-dap) via apt or prebuilt clangd.
install_cpp_tools() {
	local apt_pkgs=()
	local need_clangd=0

	if [ "${OPT_UPDATE}" -eq 1 ] || ! command -v clangd >/dev/null 2>&1; then
		need_clangd=1
		apt_pkgs+=("clangd")
	fi
	if ! command -v clang-format >/dev/null 2>&1; then
		apt_pkgs+=("clang-format")
	fi
	if ! has_lldb_dap; then
		apt_pkgs+=("lldb")
	fi

	if [ "${#apt_pkgs[@]}" -eq 0 ]; then
		log_skip "C/C++ tools (clangd, clang-format, lldb-dap) already installed."
		return
	fi

	if can_apt_install; then
		run_apt_install "${apt_pkgs[@]}"
		ensure_lldb_dap_symlink
		log_ok "Installed C/C++ apt packages: ${apt_pkgs[*]}."
		return
	fi

	if [ "${need_clangd}" -eq 1 ] && [ "${CLANGD_PREBUILT_SUPPORTED}" -eq 1 ]; then
		install_prebuilt_clangd
	else
		log_warn "No passwordless apt-get available; skipped C/C++ packages (${apt_pkgs[*]})."
	fi
}

# Download prebuilt x86_64 clangd release into ~/.local when apt-get is unavailable.
install_prebuilt_clangd() {
	local latest_url tag zip_url zip_file extract_dir dest
	latest_url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/clangd/clangd/releases/latest)"
	tag="${latest_url##*/}"
	zip_url="https://github.com/clangd/clangd/releases/download/${tag}/clangd-linux-${tag}.zip"
	zip_file="${TMP_DIR}/clangd.zip"
	extract_dir="${TMP_DIR}/clangd_extract"
	dest="${DEV_X_SHARE}/clangd"

	mkdir -p "${extract_dir}"
	curl -fsSL -o "${zip_file}" "${zip_url}"
	extract_zip "${zip_file}" "${extract_dir}"

	local unpacked
	unpacked="$(find "${extract_dir}" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
	rm -rf "${dest}"
	mv "${unpacked}" "${dest}"
	ln -sf "${dest}/bin/clangd" "${LOCAL_BIN}/clangd"
	log_ok "Installed prebuilt clangd ${tag}."
}

# Sync Lazy.nvim plugins and compile requested Tree-sitter parsers headlessly.
bootstrap_neovim() {
	local lazy_cmd="+Lazy! install"
	if [ "${OPT_UPDATE}" -eq 1 ]; then
		lazy_cmd="+Lazy! sync"
	fi

	local lazy_log="${TMP_DIR}/nvim_lazy.log"
	log_info "Syncing Neovim plugins..."
	if ! nvim --headless "${lazy_cmd}" +qa >"${lazy_log}" 2>&1; then
		cat "${lazy_log}" >&2
		die "Neovim plugin sync failed."
	fi
	log_ok "Neovim plugins ready."

	if any_extra_lang_enabled; then
		if command -v tree-sitter >/dev/null 2>&1 && has_c_compiler; then
			local ts_log="${TMP_DIR}/nvim_treesitter.log"
			log_info "Installing Tree-sitter parsers for enabled languages..."
			if ! nvim --headless "+DevXInstallParsers" +qa >"${ts_log}" 2>&1; then
				cat "${ts_log}" >&2
				log_warn "Tree-sitter parser installation reported errors."
			else
				log_ok "Tree-sitter parsers ready."
			fi
		else
			log_warn "Skipping Tree-sitter parser compilation (requires tree-sitter CLI and a C compiler)."
		fi
	fi
}

# Print a concise completion summary including PATH activation hint if needed.
print_summary() {
	local langs=()
	[ "${LANG_PYTHON}" -eq 1 ] && langs+=("python")
	[ "${LANG_TS}" -eq 1 ] && langs+=("ts")
	[ "${LANG_GO}" -eq 1 ] && langs+=("go")
	[ "${LANG_CPP}" -eq 1 ] && langs+=("cpp")

	local profile_str="base"
	if [ "${#langs[@]}" -gt 0 ]; then
		profile_str="base + ${langs[*]}"
	fi

	echo ""
	log_ok "dev-x setup complete (${profile_str})."
	if [ "${OPT_DOTFILES}" -eq 1 ]; then
		echo "Run 'source ~/.bashrc' (or open a new shell) to pick up ~/.local/bin and vim/vi aliases."
	fi
}

# Check whether any optional language profile is enabled.
any_extra_lang_enabled() {
	[ "${LANG_PYTHON}" -eq 1 ] || [ "${LANG_TS}" -eq 1 ] || [ "${LANG_GO}" -eq 1 ] || [ "${LANG_CPP}" -eq 1 ]
}

# Check whether a C compiler is available for compiling Tree-sitter parsers.
has_c_compiler() {
	command -v cc >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1 || command -v clang >/dev/null 2>&1
}

# Check whether lldb-dap (or a versioned lldb-dap-* binary) is installed.
has_lldb_dap() {
	if command -v lldb-dap >/dev/null 2>&1; then
		return 0
	fi
	compgen -G "/usr/bin/lldb-dap-*" >/dev/null 2>&1
}

# Symlink versioned lldb-dap-* into ~/.local/bin/lldb-dap if unversioned binary is missing.
ensure_lldb_dap_symlink() {
	if command -v lldb-dap >/dev/null 2>&1; then
		return
	fi
	local versioned
	versioned="$(compgen -G "/usr/bin/lldb-dap-*" | sort -V | tail -n 1 || true)"
	if [ -n "${versioned}" ] && [ -x "${versioned}" ]; then
		ln -sf "${versioned}" "${LOCAL_BIN}/lldb-dap"
	fi
}

# Check whether non-interactive apt-get package installation is available.
can_apt_install() {
	if ! command -v apt-get >/dev/null 2>&1; then
		return 1
	fi
	if [ "$(id -u)" -eq 0 ]; then
		return 0
	fi
	command -v sudo >/dev/null 2>&1 && sudo -n apt-get --version >/dev/null 2>&1
}

# Run apt-get update and install packages non-interactively.
run_apt_install() {
	if [ "$(id -u)" -eq 0 ]; then
		apt-get update -qq </dev/null
		DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@" </dev/null
	else
		sudo -n apt-get update -qq </dev/null
		DEBIAN_FRONTEND=noninteractive sudo -n apt-get install -y -qq "$@" </dev/null
	fi
}

# Extract a zip archive using unzip or python3 zipfile fallback.
extract_zip() {
	local zip_file="$1"
	local out_dir="$2"
	if command -v unzip >/dev/null 2>&1; then
		unzip -oq "${zip_file}" -d "${out_dir}"
	elif command -v python3 >/dev/null 2>&1; then
		python3 -m zipfile -e "${zip_file}" "${out_dir}"
	else
		die "Neither unzip nor python3 is available to extract ${zip_file}."
	fi
}

# Copy a file, backing up an existing different destination file first.
copy_with_backup() {
	local src="$1"
	local dst="$2"
	mkdir -p "$(dirname "${dst}")"
	if [ -f "${dst}" ]; then
		if cmp -s "${src}" "${dst}"; then
			return
		fi
		local backup="${dst}.bak.$(date +%Y%m%d%H%M%S)"
		cp "${dst}" "${backup}"
		log_info "Backed up existing ${dst} to ${backup}."
	fi
	cp "${src}" "${dst}"
	log_ok "Installed ${dst}."
}

# Convert integer 0/1 flag to Lua boolean literal.
bool_lua() {
	if [ "$1" -eq 1 ]; then
		echo "true"
	else
		echo "false"
	fi
}

# Remove temporary directory on script exit.
cleanup() {
	if [ -n "${TMP_DIR}" ] && [ -d "${TMP_DIR}" ]; then
		rm -rf "${TMP_DIR}"
	fi
}

# Logging helpers.
log_info() { echo "[info] $*"; }
log_ok() { echo "[ok]   $*"; }
log_skip() { echo "[skip] $*"; }
log_warn() { echo "[warn] $*" >&2; }
die() { echo "[err]  $*" >&2; exit 1; }

main "$@"
