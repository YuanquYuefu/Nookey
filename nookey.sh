#!/usr/bin/env bash
# ==============================================================================
# Nookey - Debian SSH 密码 / 密钥登录可视化管理工具
# Repository: https://github.com/YuanquYuefu/Nookey
# ==============================================================================

# 兼容误用 `sh nookey.sh`（Debian 默认 /bin/sh 为 dash）自动切换到 bash
if [ -z "${BASH_VERSION:-}" ]; then
    if command -v bash >/dev/null 2>&1; then
        if [ -f "$0" ]; then
            exec bash "$0" "$@"
        else
            echo "请使用 bash 运行本脚本，例如: wget -qO /usr/local/bin/nookey https://raw.githubusercontent.com/YuanquYuefu/Nookey/main/nookey.sh && chmod +x /usr/local/bin/nookey && nookey" >&2
            exit 1
        fi
    else
        echo "错误: 需要 bash 环境才能运行 Nookey。" >&2
        exit 1
    fi
fi

# 确保 Debian 下使用 su（非 su -）时也能找到 sshd 等系统命令
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

# ------------------------------------------------------------------------------
# 全局常量
# ------------------------------------------------------------------------------
readonly NOOKEY_VERSION="1.0.0"
readonly REPO_URL="https://github.com/YuanquYuefu/Nookey"
readonly RAW_URL="https://raw.githubusercontent.com/YuanquYuefu/Nookey/main/nookey.sh"
readonly WIN_PUSH_URL="https://raw.githubusercontent.com/YuanquYuefu/Nookey/main/win-push.ps1"
readonly INSTALL_PATH="/usr/local/bin/nookey"

readonly SSHD_CONFIG="/etc/ssh/sshd_config"
readonly SSHD_CONFIG_D="/etc/ssh/sshd_config.d"
readonly NOOKEY_DROPIN="${SSHD_CONFIG_D}/00-nookey.conf"
readonly BACKUP_DIR="/etc/ssh/.nookey-backups"
readonly INITIAL_BACKUP_DIR="${BACKUP_DIR}/initial"

readonly LEGACY_START="# >>> Nookey Managed Start >>>"
readonly LEGACY_END="# <<< Nookey Managed End <<<"

# 运行时全局状态
TARGET_USER="root"
OS_PRETTY="Unknown Linux"
OS_ID="unknown"
OPENSSH_VER="Unknown"
SSHD_BIN=""

# ------------------------------------------------------------------------------
# 颜色与输出工具
# ------------------------------------------------------------------------------
setup_colors() {
    if [[ -t 1 ]]; then
        C_RESET=$'\033[0m'
        C_BOLD=$'\033[1m'
        C_DIM=$'\033[2m'
        C_RED=$'\033[31m'
        C_GREEN=$'\033[32m'
        C_YELLOW=$'\033[33m'
        C_BLUE=$'\033[34m'
        C_MAGENTA=$'\033[35m'
        C_CYAN=$'\033[36m'
        C_WHITE=$'\033[97m'
        C_BRED=$'\033[1;31m'
        C_BGREEN=$'\033[1;32m'
        C_BYELLOW=$'\033[1;33m'
        C_BCYAN=$'\033[1;36m'
    else
        C_RESET="" C_BOLD="" C_DIM="" C_RED="" C_GREEN="" C_YELLOW=""
        C_BLUE="" C_MAGENTA="" C_CYAN="" C_WHITE="" C_BRED="" C_BGREEN=""
        C_BYELLOW="" C_BCYAN=""
    fi
}

cleanup_on_exit() {
    printf '%s' "${C_RESET:-}"
}

handle_sigint() {
    printf '\n%s已退出 Nookey。%s\n' "${C_CYAN:-}" "${C_RESET:-}"
    exit 0
}

trap cleanup_on_exit EXIT
trap handle_sigint INT TERM

info()  { printf '%s[信息]%s %s\n' "${C_BCYAN}" "${C_RESET}" "$*"; }
ok()    { printf '%s[成功]%s %s\n' "${C_BGREEN}" "${C_RESET}" "$*"; }
warn()  { printf '%s[警告]%s %s\n' "${C_BYELLOW}" "${C_RESET}" "$*"; }
err()   { printf '%s[错误]%s %s\n' "${C_BRED}" "${C_RESET}" "$*" >&2; }

hr() {
    printf '%s────────────────────────────────────────────────────────────%s\n' "${C_DIM}" "${C_RESET}"
}

hr_bold() {
    printf '%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n' "${C_CYAN}" "${C_RESET}"
}

pause() {
    printf '\n'
    read -r -p "${C_DIM}按回车键继续...${C_RESET}" _ || true
}

confirm() {
    local prompt="$1"
    local default="${2:-N}"
    local answer=""
    local hint="[y/N]"
    [[ "${default^^}" == "Y" ]] && hint="[Y/n]"

    read -r -p "${C_BYELLOW}${prompt} ${hint}: ${C_RESET}" answer || return 1
    answer="${answer//[$'\r\n ']/}"
    if [[ -z "$answer" ]]; then
        [[ "${default^^}" == "Y" ]] && return 0 || return 1
    fi
    [[ "${answer^^}" == "Y" || "${answer^^}" == "YES" ]]
}

# ------------------------------------------------------------------------------
# 下载工具封装（优先 wget，回退 curl）
# ------------------------------------------------------------------------------
download_to_file() {
    local url="$1"
    local dest="$2"
    if command -v wget >/dev/null 2>&1; then
        wget -qO "$dest" --timeout=15 --tries=2 "$url"
    elif command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 15 --max-time 30 -o "$dest" "$url"
    else
        err "系统未安装 wget 或 curl，无法执行网络下载。"
        return 1
    fi
}

# ------------------------------------------------------------------------------
# 权限检查与全局快捷命令安装
# ------------------------------------------------------------------------------
ensure_root() {
    if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
        return 0
    fi

    if command -v sudo >/dev/null 2>&1; then
        warn "Nookey 需要 root 权限管理 SSH 配置，正在尝试通过 sudo 提权..."
        if [[ -f "$0" && -r "$0" ]]; then
            local self_path
            self_path="$(readlink -f "$0" 2>/dev/null || echo "$0")"
            if [[ -t 0 ]]; then
                exec sudo -E bash "$self_path" "$@"
            elif [[ -e /dev/tty ]]; then
                exec sudo -E bash "$self_path" "$@" </dev/tty
            fi
        elif [[ -x "$INSTALL_PATH" ]]; then
            if [[ -t 0 ]]; then
                exec sudo -E "$INSTALL_PATH" "$@"
            elif [[ -e /dev/tty ]]; then
                exec sudo -E "$INSTALL_PATH" "$@" </dev/tty
            fi
        else
            local tmp_script
            tmp_script="$(mktemp /tmp/nookey.XXXXXX.sh)"
            if download_to_file "$RAW_URL" "$tmp_script"; then
                chmod 700 "$tmp_script"
                if [[ -e /dev/tty ]]; then
                    exec sudo -E bash "$tmp_script" "$@" </dev/tty
                else
                    exec sudo -E bash "$tmp_script" "$@"
                fi
            fi
            rm -f "$tmp_script"
        fi
    fi

    err "请使用 root 身份运行（例如: sudo -i 后再执行，或使用 sudo nookey）。"
    exit 1
}

ensure_installed() {
    local current_real=""
    local install_real=""

    if [[ -f "$0" ]]; then
        current_real="$(readlink -f "$0" 2>/dev/null || echo "$0")"
    fi
    if [[ -f "$INSTALL_PATH" ]]; then
        install_real="$(readlink -f "$INSTALL_PATH" 2>/dev/null || echo "$INSTALL_PATH")"
    fi

    # 已经直接通过 /usr/local/bin/nookey 运行
    if [[ -n "$current_real" && "$current_real" == "$install_real" ]]; then
        chmod 755 "$INSTALL_PATH" 2>/dev/null || true
        return 0
    fi

    mkdir -p "$(dirname "$INSTALL_PATH")"

    # 如果当前脚本是本地普通文件且尚未安装（或内容不同），则自动安装到 /usr/local/bin/nookey
    if [[ -f "$0" && -r "$0" ]]; then
        if [[ ! -f "$INSTALL_PATH" ]] || ! cmp -s "$0" "$INSTALL_PATH" 2>/dev/null; then
            cp -f "$0" "$INSTALL_PATH"
            chmod 755 "$INSTALL_PATH"
            ok "已自动安装全局快捷命令: ${C_BOLD}nookey${C_RESET} (${INSTALL_PATH})"
            info "以后在任意目录直接输入 ${C_BGREEN}nookey${C_RESET} 即可唤起可视化菜单！"
            sleep 1
        fi
    elif [[ ! -x "$INSTALL_PATH" ]]; then
        # 通过管道或进程替换首次运行，从 GitHub 拉取安装
        local tmp_dl
        tmp_dl="$(mktemp)"
        if download_to_file "$RAW_URL" "$tmp_dl" && bash -n "$tmp_dl" 2>/dev/null; then
            mv -f "$tmp_dl" "$INSTALL_PATH"
            chmod 755 "$INSTALL_PATH"
            ok "已自动安装全局快捷命令: ${C_BOLD}nookey${C_RESET} (${INSTALL_PATH})"
            info "以后在任意目录直接输入 ${C_BGREEN}nookey${C_RESET} 即可唤起可视化菜单！"
            sleep 1
        else
            rm -f "$tmp_dl"
            warn "未能自动安装到 ${INSTALL_PATH}，但当前会话仍可正常使用。"
        fi
    fi

    # 清理临时提权下载文件
    if [[ "$0" == /tmp/nookey.*.sh && -f "$0" ]]; then
        rm -f "$0"
    fi
}

# ------------------------------------------------------------------------------
# 系统与 OpenSSH 环境检测
# ------------------------------------------------------------------------------
init_target_user() {
    if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]] && id "${SUDO_USER}" >/dev/null 2>&1; then
        TARGET_USER="${SUDO_USER}"
    else
        TARGET_USER="root"
    fi
}

check_environment() {
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        OS_PRETTY="${PRETTY_NAME:-${NAME:-Linux}}"
        OS_ID="${ID:-unknown}"
    fi

    SSHD_BIN="$(command -v sshd 2>/dev/null || true)"
    if [[ -z "$SSHD_BIN" && -x /usr/sbin/sshd ]]; then
        SSHD_BIN="/usr/sbin/sshd"
    fi

    if [[ -z "$SSHD_BIN" || ! -f "$SSHD_CONFIG" ]]; then
        err "未检测到 OpenSSH Server（sshd 或 ${SSHD_CONFIG} 不存在）。"
        if [[ "$OS_ID" == "debian" || "$OS_ID" == "ubuntu" ]]; then
            info "在 Debian 上可通过以下命令安装: apt update && apt install -y openssh-server"
        fi
        exit 1
    fi

    OPENSSH_VER="$("$SSHD_BIN" -V 2>&1 | head -n 1 | grep -oE 'OpenSSH_[^ ,]+' || echo "OpenSSH")"

    # 确保 /run/sshd 存在（某些最小化镜像/容器下 sshd -t 需要该目录）
    if [[ ! -d /run/sshd ]]; then
        mkdir -p /run/sshd
        chmod 0755 /run/sshd
    fi
}

# ------------------------------------------------------------------------------
# 读取当前生效的 SSH 配置（优先使用 sshd -T 解析所有 Include 与优先级）
# ------------------------------------------------------------------------------
get_sshd_dump() {
    local out=""
    out="$("$SSHD_BIN" -T -C user=root -C host=localhost -C addr=127.0.0.1 2>/dev/null)" || \
        out="$("$SSHD_BIN" -T 2>/dev/null)" || true
    printf '%s\n' "$out"
}

get_effective_opt() {
    local key="${1,,}"
    local dump="$2"
    local val=""

    if [[ -n "$dump" ]]; then
        if [[ "$key" == "port" ]]; then
            val="$(printf '%s\n' "$dump" | awk -v k="$key" '$1 == k {print $2}' | paste -sd ',' -)"
        else
            val="$(printf '%s\n' "$dump" | awk -v k="$key" '$1 == k {print $2; exit}')"
        fi
    fi

    # 回退：若 sshd -T 不可用，则按 OpenSSH 首次匹配规则静态解析
    if [[ -z "$val" ]]; then
        local files=()
        if uses_sshd_config_d >/dev/null 2>&1 && [[ -d "$SSHD_CONFIG_D" ]]; then
            while IFS= read -r f; do
                [[ -f "$f" ]] && files+=("$f")
            done < <(LC_ALL=C ls -1 "${SSHD_CONFIG_D}"/*.conf 2>/dev/null || true)
        fi
        files+=("$SSHD_CONFIG")

        val="$(awk -v k="$key" '
            /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
            tolower($1) == "match" { nextfile }
            tolower($1) == k { print tolower($2); exit }
        ' "${files[@]}" 2>/dev/null || true)"
    fi

    # OpenSSH 默认值兜底
    if [[ -z "$val" ]]; then
        case "$key" in
            passwordauthentication)       val="yes" ;;
            pubkeyauthentication)         val="yes" ;;
            permitrootlogin)              val="prohibit-password" ;;
            kbdinteractiveauthentication) val="yes" ;;
            challengeresponseauthentication) val="yes" ;;
            port)                         val="22" ;;
            *)                            val="unknown" ;;
        esac
    fi

    printf '%s' "$val"
}

# 检测当前 OpenSSH 版本应使用 KbdInteractiveAuthentication 还是 ChallengeResponseAuthentication
get_kbd_auth_keyword() {
    local dump
    dump="$(get_sshd_dump)"
    if printf '%s\n' "$dump" | grep -qi '^kbdinteractiveauthentication '; then
        printf 'KbdInteractiveAuthentication'
    else
        printf 'ChallengeResponseAuthentication'
    fi
}

# 检查 /etc/ssh/sshd_config 是否在 Match 块之前启用了 Include /etc/ssh/sshd_config.d/*.conf
# 若启用，输出行号并返回 0；否则返回 1
uses_sshd_config_d() {
    local line_no
    line_no="$(awk '
        /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
        tolower($1) == "match" { exit 1 }
        tolower($1) == "include" {
            for (i = 2; i <= NF; i++) {
                if ($i ~ /^"?\/etc\/ssh\/sshd_config\.d\/\*(\.conf)?"?$/) {
                    print NR
                    found = 1
                    exit 0
                }
            }
        }
        END { if (!found) exit 1 }
    ' "$SSHD_CONFIG" 2>/dev/null || true)"

    if [[ -n "$line_no" ]]; then
        printf '%s' "$line_no"
        return 0
    fi
    return 1
}

# ------------------------------------------------------------------------------
# 用户与 SSH 公钥辅助函数
# ------------------------------------------------------------------------------
get_user_home() {
    local user="${1:-$TARGET_USER}"
    getent passwd "$user" 2>/dev/null | cut -d: -f6
}

get_user_key_file() {
    local user="${1:-$TARGET_USER}"
    local home_dir
    home_dir="$(get_user_home "$user")"
    [[ -n "$home_dir" ]] && printf '%s/.ssh/authorized_keys' "$home_dir"
}

# 统计某用户的有效公钥数
count_valid_keys() {
    local user="${1:-$TARGET_USER}"
    local key_file
    key_file="$(get_user_key_file "$user")"
    if [[ -z "$key_file" || ! -f "$key_file" ]]; then
        printf '0'
        return 0
    fi
    awk '
        /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
        /(^|[[:space:]])(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh\.com)[[:space:]]+[A-Za-z0-9+\/=]+/ { count++ }
        END { print count + 0 }
    ' "$key_file"
}

# 检查用户是否设置了可用密码: P=已设密码, L=已锁定, NP=无密码, U=未知
get_password_status() {
    local user="${1:-root}"
    local st
    st="$(passwd -S "$user" 2>/dev/null | awk '{print $2}' || true)"
    case "$st" in
        P|L|NP) printf '%s' "$st" ;;
        *)      printf 'U' ;;
    esac
}

# 修正 .ssh 目录与 authorized_keys 权限及属主
fix_ssh_permissions() {
    local user="${1:-$TARGET_USER}"
    local home_dir
    home_dir="$(get_user_home "$user")"
    [[ -z "$home_dir" || ! -d "$home_dir" ]] && return 1

    local ssh_dir="${home_dir}/.ssh"
    local key_file="${ssh_dir}/authorized_keys"
    local user_group
    user_group="$(id -gn "$user" 2>/dev/null || echo "$user")"

    mkdir -p "$ssh_dir"
    touch "$key_file"
    chmod 700 "$ssh_dir"
    chmod 600 "$key_file"
    chown "${user}:${user_group}" "$ssh_dir" "$key_file"
    return 0
}

# 校验单行公钥是否合法（使用 ssh-keygen -lf）
validate_pubkey_line() {
    local key_line="$1"
    local tmp_key
    tmp_key="$(mktemp)"
    printf '%s\n' "$key_line" > "$tmp_key"
    if ssh-keygen -l -f "$tmp_key" >/dev/null 2>&1; then
        rm -f "$tmp_key"
        return 0
    fi
    rm -f "$tmp_key"
    return 1
}

# 从一行 authorized_keys 中提取 base64 公钥主体（兼容带选项前缀的行）
extract_key_blob() {
    local line="$1"
    printf '%s\n' "$line" | awk '{
        for (i = 1; i <= NF; i++) {
            if ($i ~ /^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh\.com)$/) {
                if (i + 1 <= NF) {
                    print $(i + 1)
                    exit
                }
            }
        }
    }'
}

# 追加公钥到指定用户（带校验、去重与权限修正）
# 返回码: 0=已添加, 2=已存在跳过, 1=格式无效
append_pubkey_for_user() {
    local user="$1"
    local raw_line="$2"
    local clean_line

    # 去除 Windows 回车符及首尾空白
    clean_line="$(printf '%s' "$raw_line" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    [[ -z "$clean_line" || "$clean_line" == \#* ]] && return 1

    if ! validate_pubkey_line "$clean_line"; then
        return 1
    fi

    fix_ssh_permissions "$user" || return 1
    local key_file
    key_file="$(get_user_key_file "$user")"

    local blob
    blob="$(extract_key_blob "$clean_line")"
    if [[ -n "$blob" ]] && grep -Fq "$blob" "$key_file" 2>/dev/null; then
        return 2
    fi

    # 确保文件末尾有换行符，避免与上一条公钥黏连
    if [[ -s "$key_file" ]] && [[ -n "$(tail -c 1 "$key_file" 2>/dev/null | tr -d '\n')" ]]; then
        printf '\n' >> "$key_file"
    fi
    printf '%s\n' "$clean_line" >> "$key_file"
    fix_ssh_permissions "$user"
    return 0
}

# ------------------------------------------------------------------------------
# 备份、配置写入、校验、回滚与 SSH 服务重载引擎
# ------------------------------------------------------------------------------
snapshot_ssh_config() {
    local dest_dir="$1"
    mkdir -p "$dest_dir"
    chmod 700 "$dest_dir"
    cp -a "$SSHD_CONFIG" "${dest_dir}/sshd_config"
    if [[ -d "$SSHD_CONFIG_D" ]]; then
        mkdir -p "${dest_dir}/sshd_config.d"
        cp -a "${SSHD_CONFIG_D}/." "${dest_dir}/sshd_config.d/" 2>/dev/null || true
    fi
}

restore_ssh_snapshot() {
    local src_dir="$1"
    [[ ! -f "${src_dir}/sshd_config" ]] && return 1

    cp -a "${src_dir}/sshd_config" "$SSHD_CONFIG"
    if [[ -d "${src_dir}/sshd_config.d" ]]; then
        mkdir -p "$SSHD_CONFIG_D"
        # 清理当前 drop-in 目录后还原快照，避免残留冲突文件
        rm -f "${SSHD_CONFIG_D}"/*.conf 2>/dev/null || true
        cp -a "${src_dir}/sshd_config.d/." "${SSHD_CONFIG_D}/" 2>/dev/null || true
    else
        rm -f "$NOOKEY_DROPIN" 2>/dev/null || true
    fi
    return 0
}

ensure_initial_backup() {
    mkdir -p "$BACKUP_DIR"
    chmod 700 "$BACKUP_DIR"
    if [[ ! -d "$INITIAL_BACKUP_DIR" ]]; then
        snapshot_ssh_config "$INITIAL_BACKUP_DIR"
        date '+%Y-%m-%d %H:%M:%S' > "${INITIAL_BACKUP_DIR}/.timestamp"
    fi
}

create_timestamped_backup() {
    local label="${1:-auto}"
    ensure_initial_backup
    local ts
    ts="$(date '+%Y%m%d-%H%M%S')"
    local bdir="${BACKUP_DIR}/${ts}_${label}"
    snapshot_ssh_config "$bdir"
    date '+%Y-%m-%d %H:%M:%S' > "${bdir}/.timestamp"

    # 仅保留最近 15 份时间戳备份，避免堆积（始终保留 initial）
    local old_dirs=()
    while IFS= read -r d; do
        [[ -n "$d" ]] && old_dirs+=("$d")
    done < <(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d ! -name 'initial' | sort -r | tail -n +16)
    if [[ "${#old_dirs[@]}" -gt 0 ]]; then
        rm -rf "${old_dirs[@]}"
    fi
    printf '%s' "$bdir"
}

# 注释掉 sshd_config 中位于 Include 行之前的冲突指令
sanitize_before_include() {
    local include_line="$1"
    shift
    local keys=("$@")
    local key_regex=""
    local k
    for k in "${keys[@]}"; do
        if [[ -z "$key_regex" ]]; then
            key_regex="${k,,}"
        else
            key_regex="${key_regex}|${k,,}"
        fi
    done

    local tmp_file
    tmp_file="$(mktemp)"
    awk -v inc_line="$include_line" -v re="^(${key_regex})$" '
        NR < inc_line && $0 !~ /^[[:space:]]*#/ && $0 !~ /^[[:space:]]*$/ {
            first = tolower($1)
            sub(/=.*/, "", first)
            if (first ~ re) {
                print "# [nookey-disabled] " $0
                next
            }
        }
        { print }
    ' "$SSHD_CONFIG" > "$tmp_file"
    cat "$tmp_file" > "$SSHD_CONFIG"
    rm -f "$tmp_file"
}

# 注释掉 sshd_config.d 中字典序排在 00-nookey.conf 之前的文件中的冲突指令（极少见但防止失效）
sanitize_earlier_dropins() {
    local keys=("$@")
    local key_regex=""
    local k
    for k in "${keys[@]}"; do
        if [[ -z "$key_regex" ]]; then
            key_regex="${k,,}"
        else
            key_regex="${key_regex}|${k,,}"
        fi
    done

    local f base
    while IFS= read -r f; do
        [[ ! -f "$f" ]] && continue
        base="$(basename "$f")"
        [[ "$base" == "00-nookey.conf" ]] && break
        local tmp_file
        tmp_file="$(mktemp)"
        awk -v re="^(${key_regex})$" '
            $0 !~ /^[[:space:]]*#/ && $0 !~ /^[[:space:]]*$/ {
                first = tolower($1)
                sub(/=.*/, "", first)
                if (first ~ re) {
                    print "# [nookey-disabled] " $0
                    next
                }
            }
            { print }
        ' "$f" > "$tmp_file"
        cat "$tmp_file" > "$f"
        rm -f "$tmp_file"
    done < <(LC_ALL=C ls -1 "${SSHD_CONFIG_D}"/*.conf 2>/dev/null || true)
}

# 在 drop-in 文件 /etc/ssh/sshd_config.d/00-nookey.conf 中更新一组 Key=Value
write_dropin_settings() {
    mkdir -p "$SSHD_CONFIG_D"
    chmod 755 "$SSHD_CONFIG_D"

    declare -A kv_map=()
    local ordered_keys=()

    # 读取已有 00-nookey.conf 中的配置
    if [[ -f "$NOOKEY_DROPIN" ]]; then
        while IFS= read -r line; do
            [[ "$line" =~ ^[[:space:]]*# || "$line" =~ ^[[:space:]]*$ ]] && continue
            local ek ev
            ek="$(printf '%s\n' "$line" | awk '{print $1}')"
            ev="$(printf '%s\n' "$line" | awk '{$1=""; sub(/^[[:space:]]+/, ""); print}')"
            if [[ -n "$ek" && -n "$ev" ]]; then
                local ek_low="${ek,,}"
                if [[ -z "${kv_map[$ek_low]+x}" ]]; then
                    ordered_keys+=("$ek_low")
                fi
                kv_map["$ek_low"]="${ek} ${ev}"
            fi
        done < "$NOOKEY_DROPIN"
    fi

    # 合并新配置
    local pair nk nv nk_low
    for pair in "$@"; do
        nk="${pair%%=*}"
        nv="${pair#*=}"
        nk_low="${nk,,}"
        if [[ -z "${kv_map[$nk_low]+x}" ]]; then
            ordered_keys+=("$nk_low")
        fi
        kv_map["$nk_low"]="${nk} ${nv}"
    done

    local tmp_file
    tmp_file="$(mktemp)"
    {
        printf '# Managed by Nookey (%s)\n' "$REPO_URL"
        printf '# Updated at: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        printf '# 此文件由 Nookey 自动维护，优先级高于 50-cloud-init.conf 等配置\n\n'
        for nk_low in "${ordered_keys[@]}"; do
            printf '%s\n' "${kv_map[$nk_low]}"
        done
    } > "$tmp_file"

    chmod 644 "$tmp_file"
    mv -f "$tmp_file" "$NOOKEY_DROPIN"
}

# 在不支持 Include 的旧版 Debian (如 Debian 10) 上，维护 sshd_config 顶部的 Nookey 托管区块
write_legacy_settings() {
    declare -A kv_map=()
    local ordered_keys=()

    # 提取旧托管区块中的已有配置
    if grep -Fq "$LEGACY_START" "$SSHD_CONFIG" 2>/dev/null; then
        while IFS= read -r line; do
            [[ "$line" =~ ^[[:space:]]*# || "$line" =~ ^[[:space:]]*$ ]] && continue
            local ek ev ek_low
            ek="$(printf '%s\n' "$line" | awk '{print $1}')"
            ev="$(printf '%s\n' "$line" | awk '{$1=""; sub(/^[[:space:]]+/, ""); print}')"
            if [[ -n "$ek" && -n "$ev" ]]; then
                ek_low="${ek,,}"
                if [[ -z "${kv_map[$ek_low]+x}" ]]; then
                    ordered_keys+=("$ek_low")
                fi
                kv_map["$ek_low"]="${ek} ${ev}"
            fi
        done < <(awk -v s="$LEGACY_START" -v e="$LEGACY_END" '
            $0 == s { in_block = 1; next }
            $0 == e { in_block = 0; next }
            in_block { print }
        ' "$SSHD_CONFIG")
    fi

    # 合并新配置
    local pair nk nv nk_low
    for pair in "$@"; do
        nk="${pair%%=*}"
        nv="${pair#*=}"
        nk_low="${nk,,}"
        if [[ -z "${kv_map[$nk_low]+x}" ]]; then
            ordered_keys+=("$nk_low")
        fi
        kv_map["$nk_low"]="${nk} ${nv}"
    done

    local tmp_body tmp_new
    tmp_body="$(mktemp)"
    tmp_new="$(mktemp)"

    # 移除旧的 Nookey 托管区块
    awk -v s="$LEGACY_START" -v e="$LEGACY_END" '
        $0 == s { in_block = 1; next }
        $0 == e { in_block = 0; next }
        !in_block { print }
    ' "$SSHD_CONFIG" > "$tmp_body"

    # 将新托管区块写在文件最顶部（在所有原有指令与 Match 块之前，确保首次匹配生效）
    {
        printf '%s\n' "$LEGACY_START"
        printf '# Managed by Nookey (%s) - Updated at %s\n' "$REPO_URL" "$(date '+%Y-%m-%d %H:%M:%S')"
        for nk_low in "${ordered_keys[@]}"; do
            printf '%s\n' "${kv_map[$nk_low]}"
        done
        printf '%s\n' "$LEGACY_END"
        cat "$tmp_body"
    } > "$tmp_new"

    cat "$tmp_new" > "$SSHD_CONFIG"
    rm -f "$tmp_body" "$tmp_new"
}

# 安全重载 SSH 服务（兼容 Debian 10/11/12/13 的 ssh.service、sshd.service、ssh.socket 及 sysvinit）
reload_ssh_service() {
    if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
        if systemctl is-active --quiet ssh.service 2>/dev/null; then
            systemctl reload ssh.service 2>/dev/null || systemctl restart ssh.service
            return $?
        elif systemctl is-active --quiet sshd.service 2>/dev/null; then
            systemctl reload sshd.service 2>/dev/null || systemctl restart sshd.service
            return $?
        elif systemctl is-active --quiet ssh.socket 2>/dev/null; then
            # Debian 12/13 systemd socket 激活模式：每个新连接都会实时读取最新 sshd_config
            ok "检测到系统使用 ssh.socket 按需激活模式，新配置已对后续 SSH 连接即时生效。"
            return 0
        else
            systemctl reload ssh 2>/dev/null || systemctl restart ssh 2>/dev/null || \
            systemctl reload sshd 2>/dev/null || systemctl restart sshd 2>/dev/null
            return $?
        fi
    elif command -v service >/dev/null 2>&1; then
        service ssh reload 2>/dev/null || service ssh restart 2>/dev/null || \
        service sshd reload 2>/dev/null || service sshd restart
        return $?
    elif [[ -x /etc/init.d/ssh ]]; then
        /etc/init.d/ssh reload 2>/dev/null || /etc/init.d/ssh restart
        return $?
    else
        # 兜底：向主 sshd 进程发 SIGHUP
        local pid
        pid="$(pgrep -xo sshd 2>/dev/null || true)"
        if [[ -n "$pid" ]]; then
            kill -HUP "$pid"
            return $?
        fi
        warn "无法自动识别 SSH 服务管理器，请手动重载 SSH 服务。"
        return 1
    fi
}

# 原子化应用 SSH 配置：备份 -> 写入 -> sshd -t 语法校验（失败自动回滚）-> 重载 -> sshd -T 效果验证
apply_ssh_settings() {
    local label="$1"
    shift
    local pairs=("$@")
    local keys=()
    local p
    for p in "${pairs[@]}"; do
        keys+=("${p%%=*}")
    done

    ensure_initial_backup

    # 创建修改前临时快照以便语法错误时立即回滚
    local rollback_dir
    rollback_dir="$(mktemp -d)"
    snapshot_ssh_config "$rollback_dir"

    local include_line=""
    if include_line="$(uses_sshd_config_d)"; then
        sanitize_before_include "$include_line" "${keys[@]}"
        write_dropin_settings "${pairs[@]}"
        sanitize_earlier_dropins "${keys[@]}"
    else
        write_legacy_settings "${pairs[@]}"
    fi

    # 关键安全步骤：使用 sshd -t 校验语法
    local check_err=""
    if ! check_err="$("$SSHD_BIN" -t 2>&1)"; then
        err "SSH 配置语法校验失败（sshd -t），正在自动回滚配置！"
        printf '%s%s%s\n' "${C_RED}" "$check_err" "${C_RESET}" >&2
        restore_ssh_snapshot "$rollback_dir"
        rm -rf "$rollback_dir"
        warn "已成功回滚至修改前状态，SSH 服务未受影响。"
        return 1
    fi

    # 保存一份带时间戳的备份（保存的是本次修改前的配置，方便用户随时回滚）
    local ts_backup
    ts_backup="${BACKUP_DIR}/$(date '+%Y%m%d-%H%M%S')_${label}"
    mv "$rollback_dir" "$ts_backup"
    chmod 700 "$ts_backup"
    date '+%Y-%m-%d %H:%M:%S' > "${ts_backup}/.timestamp"

    # 清理超出 15 份的历史备份
    local old_dirs=()
    while IFS= read -r d; do
        [[ -n "$d" ]] && old_dirs+=("$d")
    done < <(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d ! -name 'initial' | sort -r | tail -n +16)
    if [[ "${#old_dirs[@]}" -gt 0 ]]; then
        rm -rf "${old_dirs[@]}"
    fi

    # 重载 SSH 服务
    if reload_ssh_service; then
        ok "SSH 配置已通过校验并重新加载服务！"
    else
        err "配置已写入，但重载 SSH 服务失败，请检查 systemctl status ssh。"
        return 1
    fi

    # 效果验证：使用 sshd -T 核实生效值
    local dump actual expected k_low
    dump="$(get_sshd_dump)"
    local mismatch=0
    for p in "${pairs[@]}"; do
        k_low="${p%%=*}"
        k_low="${k_low,,}"
        expected="${p#*=}"
        expected="${expected,,}"
        actual="$(get_effective_opt "$k_low" "$dump")"
        if [[ "$actual" != "$expected" ]]; then
            warn "注意：${p%%=*} 期望值为 ${expected}，但当前 sshd -T 生效值为 ${actual}（可能被 Match 块或其他配置文件覆盖）。"
            mismatch=1
        fi
    done

    if [[ "$mismatch" -eq 0 ]]; then
        ok "已通过 sshd -T 二次确认，所有配置均已真实生效。"
    fi

    printf '%s提示：请勿关闭当前 SSH 窗口！建议新开一个终端测试登录正常后再关闭旧连接。%s\n' "${C_BYELLOW}" "${C_RESET}"
    return 0
}

# ------------------------------------------------------------------------------
# 核心菜单功能实现
# ------------------------------------------------------------------------------

# 1. 开启密码登录
action_enable_password() {
    printf '\n%s▶ 开启密码登录%s\n' "${C_BCYAN}" "${C_RESET}"
    hr

    local dump cur_root
    dump="$(get_sshd_dump)"
    cur_root="$(get_effective_opt "permitrootlogin" "$dump")"

    local settings=("PasswordAuthentication=yes")

    if [[ "$cur_root" != "yes" ]]; then
        warn "当前 PermitRootLogin 为 ${C_BOLD}${cur_root}${C_RESET}，Root 账户暂无法使用密码登录。"
        if confirm "是否同时将 PermitRootLogin 设为 yes（允许 Root 使用密码登录）？" "Y"; then
            settings+=("PermitRootLogin=yes")
            cur_root="yes"
        fi
    fi

    if apply_ssh_settings "enable-password" "${settings[@]}"; then
        # 检查是否已设置密码
        if [[ "$cur_root" == "yes" ]]; then
            local root_pw
            root_pw="$(get_password_status "root")"
            if [[ "$root_pw" == "L" || "$root_pw" == "NP" ]]; then
                printf '\n'
                warn "检测到 root 账户尚未设置密码或已被锁定（状态: ${root_pw}）！"
                if confirm "是否立即为 root 设置登录密码？" "Y"; then
                    passwd root || warn "设置 root 密码未完成，请稍后手动执行 passwd root。"
                fi
            fi
        fi

        if [[ "$TARGET_USER" != "root" ]]; then
            local user_pw
            user_pw="$(get_password_status "$TARGET_USER")"
            if [[ "$user_pw" == "L" || "$user_pw" == "NP" ]]; then
                printf '\n'
                warn "检测到用户 ${TARGET_USER} 尚未设置密码或已被锁定（状态: ${user_pw}）！"
                if confirm "是否立即为用户 ${TARGET_USER} 设置登录密码？" "Y"; then
                    passwd "$TARGET_USER" || warn "设置密码未完成。"
                fi
            fi
        fi
    fi
}

# 2. 关闭密码登录（切换为仅密钥登录，带强防失联保护）
action_disable_password() {
    printf '\n%s▶ 关闭密码登录（仅密钥登录模式）%s\n' "${C_BCYAN}" "${C_RESET}"
    hr

    local dump cur_pubkey cur_root kbd_kw
    dump="$(get_sshd_dump)"
    cur_pubkey="$(get_effective_opt "pubkeyauthentication" "$dump")"
    cur_root="$(get_effective_opt "permitrootlogin" "$dump")"
    kbd_kw="$(get_kbd_auth_keyword)"

    local target_keys root_keys
    target_keys="$(count_valid_keys "$TARGET_USER")"
    root_keys="$(count_valid_keys "root")"

    # 防失联保护：必须至少存在一把有效公钥
    if [[ "$target_keys" -eq 0 && "$root_keys" -eq 0 ]]; then
        printf '\n'
        err "防失联拦截：未在 ${TARGET_USER} 或 root 的 authorized_keys 中检测到任何有效公钥！"
        warn "如果在没有公钥的情况下关闭密码登录，你将彻底无法 SSH 登录这台小鸡！"
        printf '\n'
        if confirm "是否现在粘贴添加你在本地生成的 SSH 公钥（.pub）？" "Y"; then
            action_add_pubkey
        else
            info "已取消操作。"
            return 0
        fi

        # 重新检测公钥数量
        target_keys="$(count_valid_keys "$TARGET_USER")"
        root_keys="$(count_valid_keys "root")"
        if [[ "$target_keys" -eq 0 && "$root_keys" -eq 0 ]]; then
            warn "仍未检测到有效公钥，已中止关闭密码登录。"
            return 0
        fi
    elif [[ "$TARGET_USER" != "root" && "$target_keys" -eq 0 && "$root_keys" -gt 0 ]]; then
        warn "注意：当前用户 ${TARGET_USER} 未配置公钥，但 root 已配置 ${root_keys} 把公钥。"
        if ! confirm "确认仅依赖 root 公钥并关闭密码登录吗？" "N"; then
            info "已取消操作。"
            return 0
        fi
    fi

    local settings=("PasswordAuthentication=no" "${kbd_kw}=no" "PubkeyAuthentication=yes")

    if [[ "$cur_pubkey" != "yes" ]]; then
        info "当前密钥登录处于关闭状态，将自动同步开启 PubkeyAuthentication yes。"
    fi

    if [[ "$cur_root" == "yes" ]]; then
        info "当前 PermitRootLogin 为 yes，关闭密码登录后建议改为 prohibit-password（仅允许 Root 密钥登录）。"
        if confirm "是否同步将 PermitRootLogin 设为 prohibit-password？" "Y"; then
            settings+=("PermitRootLogin=prohibit-password")
        fi
    fi

    # 自动校准公钥目录与文件权限
    [[ "$target_keys" -gt 0 ]] && fix_ssh_permissions "$TARGET_USER"
    [[ "$root_keys" -gt 0 ]] && fix_ssh_permissions "root"

    apply_ssh_settings "disable-password" "${settings[@]}"
}

# 3. 开启密钥登录
action_enable_pubkey() {
    printf '\n%s▶ 开启密钥登录%s\n' "${C_BCYAN}" "${C_RESET}"
    hr

    fix_ssh_permissions "$TARGET_USER"
    if [[ "$TARGET_USER" != "root" && -d /root/.ssh ]]; then
        fix_ssh_permissions "root"
    fi

    if apply_ssh_settings "enable-pubkey" "PubkeyAuthentication=yes"; then
        local keys_cnt
        keys_cnt="$(count_valid_keys "$TARGET_USER")"
        if [[ "$keys_cnt" -eq 0 ]]; then
            printf '\n'
            warn "当前用户 (${TARGET_USER}) 尚未配置 SSH 公钥，可通过主菜单 [5] 粘贴添加本地生成的 .pub 公钥。"
        else
            ok "当前用户 (${TARGET_USER}) 已配置 ${keys_cnt} 把有效公钥，且 .ssh 目录权限已自动校准。"
        fi
    fi
}

# 4. 关闭密钥登录（带防失联保护）
action_disable_pubkey() {
    printf '\n%s▶ 关闭密钥登录%s\n' "${C_BCYAN}" "${C_RESET}"
    hr

    local dump cur_pw cur_root
    dump="$(get_sshd_dump)"
    cur_pw="$(get_effective_opt "passwordauthentication" "$dump")"
    cur_root="$(get_effective_opt "permitrootlogin" "$dump")"

    if [[ "$cur_pw" != "yes" ]]; then
        err "防失联拦截：当前密码登录已关闭（PasswordAuthentication=${cur_pw}）！"
        warn "若再关闭密钥登录，所有 SSH 登录方式都将不可用。请先通过菜单 [1] 开启密码登录。"
        return 0
    fi

    local settings=("PubkeyAuthentication=no")

    if [[ "$TARGET_USER" == "root" && "$cur_root" != "yes" ]]; then
        warn "当前 PermitRootLogin 为 ${cur_root}（不允许 Root 密码登录），关闭密钥登录后 Root 将无法登录！"
        if confirm "是否同时将 PermitRootLogin 设为 yes（允许 Root 密码登录）？" "Y"; then
            settings+=("PermitRootLogin=yes")
        else
            if ! confirm "确定保持 PermitRootLogin=${cur_root} 并继续关闭密钥登录？" "N"; then
                info "已取消操作。"
                return 0
            fi
        fi
    fi

    if ! confirm "确认关闭 SSH 密钥登录（PubkeyAuthentication=no）？" "N"; then
        info "已取消操作。"
        return 0
    fi

    apply_ssh_settings "disable-pubkey" "${settings[@]}"
}

# 5. 添加 SSH 公钥（支持 SSH Agent 自动检测 / Windows 一键无脑推送 / 直接粘贴 .pub）
action_add_pubkey() {
    printf '\n%s▶ 添加 SSH 公钥（目标用户: %s）%s\n' "${C_BCYAN}" "$TARGET_USER" "${C_RESET}"
    hr

    # 若当前连接开启了 SSH Agent 转发 (ssh -A)，可直接免复制一键导入本地公钥
    if [[ -n "${SSH_AUTH_SOCK:-}" ]] && command -v ssh-add >/dev/null 2>&1; then
        local agent_keys=""
        agent_keys="$(ssh-add -L 2>/dev/null || true)"
        if [[ -n "$agent_keys" && "$agent_keys" != *"The agent has no identities"* ]]; then
            local agent_cnt
            agent_cnt="$(printf '%s\n' "$agent_keys" | grep -cE '^(ssh-|ecdsa-|sk-)' || true)"
            if [[ "$agent_cnt" -gt 0 ]]; then
                ok "检测到当前 SSH 会话已转发本地密钥代理，共发现 ${agent_cnt} 把本地公钥！"
                if confirm "是否直接一键导入这 ${agent_cnt} 把本地公钥（无需手动复制粘贴）？" "Y"; then
                    local added=0 skipped=0 line rc
                    while IFS= read -r line || [[ -n "$line" ]]; do
                        [[ -z "$line" ]] && continue
                        rc=0
                        append_pubkey_for_user "$TARGET_USER" "$line" || rc=$?
                        case "$rc" in
                            0) added=$((added + 1)) ;;
                            2) skipped=$((skipped + 1)) ;;
                        esac
                    done <<< "$agent_keys"
                    ok "导入完成：新增 ${added} 把，跳过已存在 ${skipped} 把，权限已自动校准！"
                    local dump cur_pub
                    dump="$(get_sshd_dump)"
                    cur_pub="$(get_effective_opt "pubkeyauthentication" "$dump")"
                    if [[ "$cur_pub" != "yes" && "$added" -gt 0 ]]; then
                        if confirm "检测到当前密钥登录未开启，是否顺便开启密钥登录？" "Y"; then
                            apply_ssh_settings "enable-pubkey" "PubkeyAuthentication=yes"
                        fi
                    fi
                    return 0
                fi
                printf '\n'
            fi
        fi
    fi

    printf '%s方式一（推荐 · 最无脑，免找文件/免复制粘贴）：%s\n' "${C_BGREEN}" "${C_RESET}"
    printf '  在本地 Windows PowerShell 中直接执行以下命令，自动识别本机公钥并一键推上来：\n'
    printf '  %sirm %s | iex%s\n\n' "${C_CYAN}" "$WIN_PUSH_URL" "${C_RESET}"

    printf '%s方式二（手动粘贴本地 .pub 公钥）：%s\n' "${C_BOLD}" "${C_RESET}"
    printf '  在本地 PowerShell 运行 %scat ~\\.ssh\\id_ed25519.pub | clip%s 复制公钥后，在下方直接右键粘贴回车。\n' "${C_CYAN}" "${C_RESET}"
    printf '  %s注意：请粘贴带 .pub 后缀的公钥，切勿粘贴私钥！直接回车或输入 q 返回。%s\n' "${C_DIM}" "${C_RESET}"
    hr

    local pubkey=""
    read -r -p "请粘贴 SSH 公钥: " pubkey || return 0
    local trimmed
    trimmed="$(printf '%s' "$pubkey" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"

    if [[ -z "$trimmed" || "$trimmed" == "q" || "$trimmed" == "Q" ]]; then
        info "已取消添加。"
        return 0
    fi

    if [[ "$trimmed" == *"PRIVATE KEY"* ]]; then
        err "检测到你粘贴的是私钥！切勿将私钥上传到服务器，请复制带 .pub 后缀的公钥文件内容。"
        return 0
    fi

    local rc=0
    append_pubkey_for_user "$TARGET_USER" "$trimmed" || rc=$?
    case "$rc" in
        0)
            ok "公钥已成功写入 $(get_user_key_file "$TARGET_USER")，且 .ssh (700) 与 authorized_keys (600) 权限已自动校准！"
            local dump cur_pub
            dump="$(get_sshd_dump)"
            cur_pub="$(get_effective_opt "pubkeyauthentication" "$dump")"
            if [[ "$cur_pub" != "yes" ]]; then
                if confirm "检测到当前密钥登录未开启，是否顺便开启密钥登录？" "Y"; then
                    apply_ssh_settings "enable-pubkey" "PubkeyAuthentication=yes"
                fi
            fi
            ;;
        2)
            warn "该公钥已存在于 authorized_keys 中，无需重复添加。"
            ;;
        *)
            err "公钥格式无效！请确认复制的是完整的单行 .pub 公钥（例如以 ssh-ed25519 或 ssh-rsa 开头）。"
            ;;
    esac
}

# CLI 快捷写入公钥（支持参数或管道 stdin，如 cat id_ed25519.pub | ssh root@IP "nookey add-key"）
action_add_key_cli() {
    local raw_input="${1:-}"
    if [[ -z "$raw_input" && ! -t 0 ]]; then
        raw_input="$(cat)"
    fi
    if [[ -z "$raw_input" ]]; then
        err "未收到公钥内容。用法: nookey add-key \"ssh-ed25519 AAAA...\" 或通过管道传入。"
        return 1
    fi

    local added=0 skipped=0 invalid=0 line rc
    while IFS= read -r line || [[ -n "$line" ]]; do
        local trimmed
        trimmed="$(printf '%s' "$line" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        [[ -z "$trimmed" || "$trimmed" == \#* ]] && continue
        if [[ "$trimmed" == *"PRIVATE KEY"* ]]; then
            err "检测到私钥内容，已拒绝写入！"
            return 1
        fi
        rc=0
        append_pubkey_for_user "$TARGET_USER" "$trimmed" || rc=$?
        case "$rc" in
            0) added=$((added + 1)) ;;
            2) skipped=$((skipped + 1)) ;;
            *) invalid=$((invalid + 1)) ;;
        esac
    done <<< "$raw_input"

    if [[ "$added" -gt 0 || "$skipped" -gt 0 ]]; then
        ok "公钥处理完成（用户: ${TARGET_USER}）：新增 ${added} 把，跳过已存在 ${skipped} 把（无效行 ${invalid}）。"
        return 0
    else
        err "未能写入任何有效 SSH 公钥（无效行 ${invalid}）。"
        return 1
    fi
}

# 6. 查看 / 删除已授权公钥
action_manage_pubkeys() {
    printf '\n%s▶ 查看 / 管理已授权公钥（目标用户: %s）%s\n' "${C_BCYAN}" "$TARGET_USER" "${C_RESET}"
    hr

    local key_file
    key_file="$(get_user_key_file "$TARGET_USER")"
    if [[ -z "$key_file" || ! -f "$key_file" ]]; then
        warn "未找到公钥文件 (${key_file:-未知})。"
        return 0
    fi

    local line_nums=()
    local line_texts=()
    local ln=0
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        ln=$((ln + 1))
        local trimmed
        trimmed="$(printf '%s' "$line" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        [[ -z "$trimmed" || "$trimmed" == \#* ]] && continue
        line_nums+=("$ln")
        line_texts+=("$trimmed")
    done < "$key_file"

    if [[ "${#line_nums[@]}" -eq 0 ]]; then
        warn "当前用户 (${TARGET_USER}) 的 authorized_keys 中没有任何有效公钥。"
        return 0
    fi

    info "公钥文件路径: ${key_file}（共 ${#line_nums[@]} 把）"
    printf '\n'

    local i fp tmp_k
    tmp_k="$(mktemp)"
    for ((i = 0; i < ${#line_nums[@]}; i++)); do
        printf '%s\n' "${line_texts[$i]}" > "$tmp_k"
        fp="$(ssh-keygen -l -f "$tmp_k" 2>/dev/null || echo "[无法解析指纹] ${line_texts[$i]:0:50}...")"
        printf '  %s[%d]%s %s\n' "${C_BGREEN}" "$((i + 1))" "${C_RESET}" "$fp"
    done
    rm -f "$tmp_k"

    printf '\n'
    local del_idx=""
    read -r -p "输入要删除的公钥编号（直接回车返回主菜单）: " del_idx || return 0
    del_idx="${del_idx//[$'\r\n ']/}"
    [[ -z "$del_idx" ]] && return 0

    if [[ ! "$del_idx" =~ ^[0-9]+$ ]] || (( del_idx < 1 || del_idx > ${#line_nums[@]} )); then
        err "编号超出范围。"
        return 0
    fi

    # 防失联检测：删除最后一把公钥时检查密码登录是否开启
    if [[ "${#line_nums[@]}" -eq 1 ]]; then
        local dump cur_pw
        dump="$(get_sshd_dump)"
        cur_pw="$(get_effective_opt "passwordauthentication" "$dump")"
        if [[ "$cur_pw" != "yes" ]]; then
            err "防失联拦截：这是 ${TARGET_USER} 的最后一把公钥，且当前密码登录已关闭！"
            warn "请先开启密码登录或添加新公钥后再删除此公钥。"
            return 0
        fi
    fi

    local target_ln="${line_nums[$((del_idx - 1))]}"
    if ! confirm "确认删除编号 [${del_idx}] 的公钥吗？" "N"; then
        info "已取消删除。"
        return 0
    fi

    local tmp_out
    tmp_out="$(mktemp)"
    awk -v skip="$target_ln" 'NR != skip { print }' "$key_file" > "$tmp_out"
    cat "$tmp_out" > "$key_file"
    rm -f "$tmp_out"
    fix_ssh_permissions "$TARGET_USER"
    ok "已删除编号 [${del_idx}] 的公钥。"
}

# 7. Root 登录策略 / 修改密码 / 切换管理用户
action_root_and_password() {
    while true; do
        printf '\n%s▶ Root 登录策略与账户管理%s\n' "${C_BCYAN}" "${C_RESET}"
        hr
        local dump cur_root cur_pw cur_pub
        dump="$(get_sshd_dump)"
        cur_root="$(get_effective_opt "permitrootlogin" "$dump")"
        cur_pw="$(get_effective_opt "passwordauthentication" "$dump")"
        cur_pub="$(get_effective_opt "pubkeyauthentication" "$dump")"

        printf '  当前 PermitRootLogin : %s%s%s\n' "${C_BOLD}" "$cur_root" "${C_RESET}"
        printf '  当前密钥管理目标用户 : %s%s%s\n' "${C_BOLD}" "$TARGET_USER" "${C_RESET}"
        printf '\n'
        printf '  %s1.%s 允许 Root 使用密码与密钥登录 (PermitRootLogin yes)\n' "${C_BGREEN}" "${C_RESET}"
        printf '  %s2.%s 仅允许 Root 使用密钥登录     (PermitRootLogin prohibit-password)\n' "${C_BGREEN}" "${C_RESET}"
        printf '  %s3.%s 完全禁止 Root 直接 SSH 登录  (PermitRootLogin no)\n' "${C_BYELLOW}" "${C_RESET}"
        printf '  %s4.%s 修改 root 账户密码           (passwd root)\n' "${C_CYAN}" "${C_RESET}"
        printf '  %s5.%s 切换密钥管理的目标用户       (当前: %s)\n' "${C_CYAN}" "${C_RESET}" "$TARGET_USER"
        printf '  %s0.%s 返回主菜单\n' "${C_DIM}" "${C_RESET}"
        printf '\n'

        local ch=""
        read -r -p "请选择 [0-5]: " ch || return 0
        case "$ch" in
            1)
                apply_ssh_settings "root-yes" "PermitRootLogin=yes"
                pause
                ;;
            2)
                local root_keys
                root_keys="$(count_valid_keys "root")"
                if [[ "$root_keys" -eq 0 ]]; then
                    warn "检测到 root 尚未配置任何公钥！设为 prohibit-password 后 root 将无法用密码登录。"
                    if ! confirm "仍要继续将 PermitRootLogin 设为 prohibit-password？" "N"; then
                        info "已取消操作。"
                        pause
                        continue
                    fi
                fi
                if [[ "$cur_pub" != "yes" ]]; then
                    warn "当前密钥登录（PubkeyAuthentication）为关闭状态，将同步开启以防 root 无法登录。"
                    apply_ssh_settings "root-prohibit-pw" "PermitRootLogin=prohibit-password" "PubkeyAuthentication=yes"
                else
                    apply_ssh_settings "root-prohibit-pw" "PermitRootLogin=prohibit-password"
                fi
                pause
                ;;
            3)
                warn "危险提醒：禁用 Root 直接登录前，请确认你已有其他可登录且具备 sudo 权限的普通账户！"
                if confirm "确认将 PermitRootLogin 设为 no？" "N"; then
                    apply_ssh_settings "root-no" "PermitRootLogin=no"
                else
                    info "已取消操作。"
                fi
                pause
                ;;
            4)
                passwd root || warn "修改 root 密码未完成。"
                pause
                ;;
            5)
                printf '\n'
                info "当前系统可登录用户参考:"
                awk -F: '$3 == 0 || ($3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false)$/) { printf "  - %s (home: %s)\n", $1, $6 }' /etc/passwd
                printf '\n'
                local new_user=""
                read -r -p "请输入要切换的用户名（直接回车取消）: " new_user || continue
                new_user="${new_user//[$'\r\n ']/}"
                if [[ -n "$new_user" ]]; then
                    if id "$new_user" >/dev/null 2>&1; then
                        TARGET_USER="$new_user"
                        ok "已将密钥管理目标用户切换为: ${TARGET_USER}"
                    else
                        err "用户 ${new_user} 不存在。"
                    fi
                fi
                pause
                ;;
            0|"")
                return 0
                ;;
            *)
                warn "无效选项。"
                ;;
        esac
    done
}

# 8. 配置查看、备份与一键回滚
action_backup_restore() {
    while true; do
        printf '\n%s▶ SSH 配置查看、备份与恢复%s\n' "${C_BCYAN}" "${C_RESET}"
        hr
        printf '  %s1.%s 查看当前 Nookey 托管配置与 sshd -T 关键生效值\n' "${C_BGREEN}" "${C_RESET}"
        printf '  %s2.%s 立即创建一次手动备份\n' "${C_BGREEN}" "${C_RESET}"
        printf '  %s3.%s 从历史备份恢复（含首次使用前的原始备份）\n' "${C_BYELLOW}" "${C_RESET}"
        printf '  %s0.%s 返回主菜单\n' "${C_DIM}" "${C_RESET}"
        printf '\n'

        local ch=""
        read -r -p "请选择 [0-3]: " ch || return 0
        case "$ch" in
            1)
                printf '\n%s[sshd -T 当前真实生效关键配置]%s\n' "${C_BCYAN}" "${C_RESET}"
                get_sshd_dump | grep -iE '^(port|permitrootlogin|passwordauthentication|pubkeyauthentication|kbdinteractiveauthentication|challengeresponseauthentication|usepam) ' || true
                printf '\n'
                if [[ -f "$NOOKEY_DROPIN" ]]; then
                    printf '%s[%s 内容]%s\n' "${C_BCYAN}" "$NOOKEY_DROPIN" "${C_RESET}"
                    cat "$NOOKEY_DROPIN"
                elif grep -Fq "$LEGACY_START" "$SSHD_CONFIG" 2>/dev/null; then
                    printf '%s[%s 中的 Nookey 托管区块]%s\n' "${C_BCYAN}" "$SSHD_CONFIG" "${C_RESET}"
                    awk -v s="$LEGACY_START" -v e="$LEGACY_END" '
                        $0 == s { p = 1 }
                        p { print }
                        $0 == e { p = 0 }
                    ' "$SSHD_CONFIG"
                else
                    info "尚未写入任何 Nookey 托管配置。"
                fi
                pause
                ;;
            2)
                local bpath
                bpath="$(create_timestamped_backup "manual")"
                ok "已创建手动备份: ${bpath}"
                pause
                ;;
            3)
                if [[ ! -d "$BACKUP_DIR" ]]; then
                    warn "暂无任何备份记录。"
                    pause
                    continue
                fi
                local backups=()
                if [[ -d "$INITIAL_BACKUP_DIR" ]]; then
                    backups+=("$INITIAL_BACKUP_DIR")
                fi
                while IFS= read -r d; do
                    [[ -n "$d" ]] && backups+=("$d")
                done < <(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d ! -name 'initial' | sort -r)

                if [[ "${#backups[@]}" -eq 0 ]]; then
                    warn "暂无可用备份。"
                    pause
                    continue
                fi

                printf '\n'
                info "可用备份列表:"
                local i bname bts
                for ((i = 0; i < ${#backups[@]}; i++)); do
                    bname="$(basename "${backups[$i]}")"
                    bts="$(cat "${backups[$i]}/.timestamp" 2>/dev/null || echo "未知时间")"
                    if [[ "$bname" == "initial" ]]; then
                        printf '  %s[%d]%s %s首次运行前原始备份 (initial)%s - %s\n' "${C_BGREEN}" "$((i + 1))" "${C_RESET}" "${C_BOLD}" "${C_RESET}" "$bts"
                    else
                        printf '  %s[%d]%s %s - %s\n' "${C_CYAN}" "$((i + 1))" "${C_RESET}" "$bname" "$bts"
                    fi
                done

                printf '\n'
                local sel=""
                read -r -p "输入要恢复的备份编号（直接回车取消）: " sel || continue
                sel="${sel//[$'\r\n ']/}"
                [[ -z "$sel" ]] && continue
                if [[ ! "$sel" =~ ^[0-9]+$ ]] || (( sel < 1 || sel > ${#backups[@]} )); then
                    err "编号无效。"
                    pause
                    continue
                fi

                local chosen="${backups[$((sel - 1))]}"
                if ! confirm "确认恢复备份 $(basename "$chosen") 并重载 SSH 服务？" "N"; then
                    info "已取消恢复。"
                    pause
                    continue
                fi

                local rollback_dir
                rollback_dir="$(mktemp -d)"
                snapshot_ssh_config "$rollback_dir"

                if restore_ssh_snapshot "$chosen" && "$SSHD_BIN" -t >/dev/null 2>&1; then
                    rm -rf "$rollback_dir"
                    reload_ssh_service && ok "备份恢复成功并已重载 SSH 服务！"
                else
                    err "恢复后的配置未通过 sshd -t 校验，已自动撤销恢复操作！"
                    restore_ssh_snapshot "$rollback_dir"
                    rm -rf "$rollback_dir"
                fi
                pause
                ;;
            0|"")
                return 0
                ;;
            *)
                warn "无效选项。"
                ;;
        esac
    done
}

# 9. 更新 Nookey 脚本
action_update() {
    printf '\n%s▶ 更新 Nookey 脚本%s\n' "${C_BCYAN}" "${C_RESET}"
    hr
    info "正在从 GitHub 拉取最新版本: ${RAW_URL}"

    local tmp_file
    tmp_file="$(mktemp)"
    if ! download_to_file "$RAW_URL" "$tmp_file"; then
        rm -f "$tmp_file"
        err "下载失败，请检查网络连接或仓库地址。"
        return 1
    fi

    # 校验下载内容确实是合法的 Nookey 脚本
    if ! grep -q 'NOOKEY_VERSION=' "$tmp_file" || ! bash -n "$tmp_file" 2>/dev/null; then
        rm -f "$tmp_file"
        err "下载的文件校验未通过（可能遇到网络劫持或 404），已放弃覆盖。"
        return 1
    fi

    local new_ver
    new_ver="$(grep -m1 'NOOKEY_VERSION=' "$tmp_file" | cut -d'"' -f2 || echo "unknown")"
    mkdir -p "$(dirname "$INSTALL_PATH")"
    mv -f "$tmp_file" "$INSTALL_PATH"
    chmod 755 "$INSTALL_PATH"

    ok "Nookey 已更新完成！当前版本: ${NOOKEY_VERSION} -> 最新版本: ${new_ver}"
    if [[ "${1:-interactive}" == "interactive" ]]; then
        info "正在重新启动最新版 Nookey..."
        sleep 1
        exec "$INSTALL_PATH"
    fi
}

# 10. 卸载 Nookey
action_uninstall() {
    printf '\n%s▶ 卸载 Nookey%s\n' "${C_BYELLOW}" "${C_RESET}"
    hr
    if ! confirm "确认卸载 Nookey 快捷命令 (${INSTALL_PATH}) 吗？" "N"; then
        info "已取消卸载。"
        return 0
    fi

    if [[ -d "$INITIAL_BACKUP_DIR" ]]; then
        if confirm "是否同时将 SSH 配置还原为首次使用 Nookey 前的原始状态？" "N"; then
            local rollback_dir
            rollback_dir="$(mktemp -d)"
            snapshot_ssh_config "$rollback_dir"
            if restore_ssh_snapshot "$INITIAL_BACKUP_DIR" && "$SSHD_BIN" -t >/dev/null 2>&1; then
                rm -rf "$rollback_dir"
                reload_ssh_service || true
                ok "SSH 配置已还原为初始状态。"
            else
                restore_ssh_snapshot "$rollback_dir"
                rm -rf "$rollback_dir"
                warn "还原初始备份时校验失败，已保持当前 SSH 配置不变。"
            fi
        else
            info "保留当前 SSH 登录配置不变。"
        fi
    fi

    if [[ -d "$BACKUP_DIR" ]]; then
        if confirm "是否清理 Nookey 历史备份目录 (${BACKUP_DIR})？" "N"; then
            rm -rf "$BACKUP_DIR"
            ok "已清理备份目录。"
        fi
    fi

    rm -f "$INSTALL_PATH"
    ok "Nookey 已卸载完成，感谢使用！"
    exit 0
}

# ------------------------------------------------------------------------------
# 状态面板与可视化主菜单
# ------------------------------------------------------------------------------
format_bool_badge() {
    local val="${1,,}"
    if [[ "$val" == "yes" ]]; then
        printf '%s● 已开启%s' "${C_BGREEN}" "${C_RESET}"
    elif [[ "$val" == "no" ]]; then
        printf '%s○ 已关闭%s' "${C_BRED}" "${C_RESET}"
    else
        printf '%s? %s%s' "${C_BYELLOW}" "$val" "${C_RESET}"
    fi
}

format_root_badge() {
    local val="${1,,}"
    case "$val" in
        yes)
            printf '%s允许密码与密钥 (yes)%s' "${C_BYELLOW}" "${C_RESET}"
            ;;
        prohibit-password|without-password)
            printf '%s仅允许密钥 (prohibit-password)%s' "${C_BGREEN}" "${C_RESET}"
            ;;
        no)
            printf '%s禁止直接登录 (no)%s' "${C_BRED}" "${C_RESET}"
            ;;
        *)
            printf '%s%s%s' "${C_CYAN}" "$val" "${C_RESET}"
            ;;
    esac
}

print_status_panel() {
    local dump pw_auth pub_auth root_login ssh_port
    dump="$(get_sshd_dump)"
    pw_auth="$(get_effective_opt "passwordauthentication" "$dump")"
    pub_auth="$(get_effective_opt "pubkeyauthentication" "$dump")"
    root_login="$(get_effective_opt "permitrootlogin" "$dump")"
    ssh_port="$(get_effective_opt "port" "$dump")"

    local key_cnt key_badge
    key_cnt="$(count_valid_keys "$TARGET_USER")"
    if [[ "$key_cnt" -gt 0 ]]; then
        key_badge="${C_BGREEN}已配置 ${key_cnt} 把公钥${C_RESET}"
    else
        key_badge="${C_BYELLOW}未配置公钥${C_RESET}"
    fi

    local cfg_mode
    if uses_sshd_config_d >/dev/null 2>&1; then
        cfg_mode="drop-in (00-nookey.conf)"
    else
        cfg_mode="legacy (sshd_config)"
    fi

    hr_bold
    printf '  %sNookey%s %sv%s%s  %s— Debian SSH 密码/密钥登录管理工具%s\n' \
        "${C_BCYAN}" "${C_RESET}" "${C_DIM}" "$NOOKEY_VERSION" "${C_RESET}" "${C_WHITE}" "${C_RESET}"
    printf '  %s仓库: %s%s\n' "${C_DIM}" "$REPO_URL" "${C_RESET}"
    hr_bold
    printf '  系统环境 : %s%s%s | %s%s%s\n' "${C_WHITE}" "$OS_PRETTY" "${C_RESET}" "${C_DIM}" "$OPENSSH_VER" "${C_RESET}"
    printf '  SSH 端口 : %s%s%s  %s| 配置模式: %s%s\n' "${C_CYAN}" "$ssh_port" "${C_RESET}" "${C_DIM}" "$cfg_mode" "${C_RESET}"
    hr
    printf '  密码登录 (Password) : %s\n' "$(format_bool_badge "$pw_auth")"
    printf '  密钥登录 (Pubkey)   : %s\n' "$(format_bool_badge "$pub_auth")"
    printf '  Root 登录策略       : %s\n' "$(format_root_badge "$root_login")"
    printf '  公钥状态 (%s%-4s%s)     : %s\n' "${C_CYAN}" "$TARGET_USER" "${C_RESET}" "$key_badge"
    if [[ "$TARGET_USER" != "root" ]]; then
        local root_cnt
        root_cnt="$(count_valid_keys "root")"
        printf '  Root 公钥数量       : %s%s 把%s\n' "${C_DIM}" "$root_cnt" "${C_RESET}"
    fi
    hr
}

show_main_menu() {
    while true; do
        [[ -t 1 ]] && clear
        print_status_panel

        printf '  %s【登录方式开关】%s\n' "${C_BOLD}" "${C_RESET}"
        printf '   %s1.%s 开启密码登录         %s(允许密码认证并按需放行 Root)%s\n' "${C_BGREEN}" "${C_RESET}" "${C_DIM}" "${C_RESET}"
        printf '   %s2.%s 关闭密码登录         %s(切换仅密钥登录，内置防失联校验)%s\n' "${C_BYELLOW}" "${C_RESET}" "${C_DIM}" "${C_RESET}"
        printf '   %s3.%s 开启密钥登录         %s(启用公钥认证并校准 .ssh 权限)%s\n' "${C_BGREEN}" "${C_RESET}" "${C_DIM}" "${C_RESET}"
        printf '   %s4.%s 关闭密钥登录         %s(禁用公钥认证，自动校验密码登录)%s\n' "${C_BRED}" "${C_RESET}" "${C_DIM}" "${C_RESET}"
        printf '\n'
        printf '  %s【公钥与账户管理】%s\n' "${C_BOLD}" "${C_RESET}"
        printf '   %s5.%s 添加 SSH 公钥        %s(粘贴本地生成的 .pub 公钥并校验权限)%s\n' "${C_CYAN}" "${C_RESET}" "${C_DIM}" "${C_RESET}"
        printf '   %s6.%s 查看 / 删除已授权公钥\n' "${C_CYAN}" "${C_RESET}"
        printf '   %s7.%s Root 登录策略 / 修改密码 / 切换用户\n' "${C_CYAN}" "${C_RESET}"
        printf '\n'
        printf '  %s【备份与工具】%s\n' "${C_BOLD}" "${C_RESET}"
        printf '   %s8.%s 配置查看 / 备份与一键回滚\n' "${C_MAGENTA}" "${C_RESET}"
        printf '   %s9.%s 更新 Nookey 脚本\n' "${C_MAGENTA}" "${C_RESET}"
        printf '  %s10.%s 卸载 Nookey\n' "${C_RED}" "${C_RESET}"
        printf '   %s0.%s 退出菜单\n' "${C_DIM}" "${C_RESET}"
        hr

        local choice=""
        read -r -p "请输入选项编号 [0-10]: " choice || {
            printf '\n'
            exit 0
        }
        choice="${choice//[$'\r\n ']/}"

        case "$choice" in
            1)  action_enable_password;  pause ;;
            2)  action_disable_password; pause ;;
            3)  action_enable_pubkey;    pause ;;
            4)  action_disable_pubkey;   pause ;;
            5)  action_add_pubkey;       pause ;;
            6)  action_manage_pubkeys;   pause ;;
            7)  action_root_and_password ;;
            8)  action_backup_restore ;;
            9)  action_update "interactive"; pause ;;
            10) action_uninstall; pause ;;
            0|q|Q|exit)
                printf '%s再见！随时输入 nookey 可再次打开菜单。%s\n' "${C_CYAN}" "${C_RESET}"
                exit 0
                ;;
            *)
                warn "无效的选项: ${choice}，请输入 0 到 10 之间的数字。"
                sleep 1
                ;;
        esac
    done
}

show_help() {
    cat <<EOF
Nookey v${NOOKEY_VERSION} - Debian SSH 密码 / 密钥登录可视化管理工具
仓库地址: ${REPO_URL}

用法:
  nookey                  打开交互式可视化管理菜单
  nookey status           快速查看当前 SSH 认证生效状态
  nookey add-key [公钥]   添加 SSH 公钥（支持参数或管道 stdin）
  nookey update           从 GitHub 更新至最新版本
  nookey uninstall        卸载 Nookey 快捷命令
  nookey -v|--version     显示版本号
  nookey -h|--help        显示帮助信息
EOF
}

# ------------------------------------------------------------------------------
# 主入口
# ------------------------------------------------------------------------------
main() {
    setup_colors

    case "${1:-}" in
        -v|--version)
            printf 'Nookey v%s\n' "$NOOKEY_VERSION"
            exit 0
            ;;
        -h|--help)
            show_help
            exit 0
            ;;
    esac

    ensure_root "$@"
    ensure_installed

    # 若通过管道（如 wget -qO- ... | bash）进入交互模式，重新绑定到 /dev/tty
    if [[ $# -eq 0 && ! -t 0 ]]; then
        if [[ -e /dev/tty && -x "$INSTALL_PATH" ]]; then
            exec "$INSTALL_PATH" </dev/tty
        elif [[ -e /dev/tty ]]; then
            exec </dev/tty
        else
            err "当前终端不支持交互式菜单（缺少 TTY），可使用 'nookey status' 查看状态。"
            exit 1
        fi
    fi

    init_target_user
    check_environment

    case "${1:-}" in
        "")
            if [[ "$OS_ID" != "debian" && "$OS_ID" != "ubuntu" ]]; then
                warn "检测到当前系统为 ${OS_PRETTY}（非 Debian/Ubuntu），本工具主要面向 Debian OpenSSH 设计，操作前请留意备份。"
                sleep 1
            fi
            show_main_menu
            ;;
        status)
            print_status_panel
            ;;
        add-key)
            shift
            action_add_key_cli "${1:-}"
            ;;
        update)
            action_update "cli"
            ;;
        uninstall)
            action_uninstall
            ;;
        *)
            err "未知子命令: $1"
            show_help
            exit 1
            ;;
    esac
}

main "$@"
