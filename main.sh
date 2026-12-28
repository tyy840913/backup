#!/bin/bash

# 颜色配置
COLOR_TITLE=$'\033[1;36m'
COLOR_OPTION=$'\033[1;33m'
COLOR_DIVIDER=$'\033[1;34m'
COLOR_INPUT=$'\033[1;35m'
COLOR_ERROR=$'\033[1;31m'
COLOR_RESET=$'\033[0m'

# 基础配置
original_url="https://raw.githubusercontent.com/tyy840913/backup/main"
proxy_url="https://cdn.woskee.nyc.mn/raw.githubusercontent.com/tyy840913/backup/main"

# 检查是否设置了代理
if [ -n "$http_proxy" ] || [ -n "$https_proxy" ]; then
    echo -e "${COLOR_TITLE}检测到终端设置了代理，将直接使用GitHub地址。${COLOR_RESET}"
    base_url="$original_url"
else
    base_url="$proxy_url"
fi

memory_tmpdir="/dev/shm/script_platform_$$"
catalog_file="${memory_tmpdir}/cata.txt"
descriptions=()
filenames=()
menu_indices=()   # 显示序号 -> descriptions/filenames 的真实下标

# ============================================================
# 内联脚本区（直接写在主脚本中，不下载子脚本）
# 新增内联项：在 inline_keys / inline_descriptions 各加一项，
#            并在下方 run_inline() 的 case 中加对应分支即可。
# 菜单区在 cata.txt；内联区只在本文件。
# ============================================================
inline_keys=("xiaoya")
inline_descriptions=("xiaoya-alist部署（第三方命令）")

# 内联脚本下载的 CDN 加速前缀（拼接在原始 URL 前面）
CDN_PROXY="https://cdn.woskee.nyc.mn/"

# 退出时清理函数
cleanup() {
    echo -e "\n${COLOR_TITLE}清理内存临时文件...${COLOR_RESET}"
    # 安全删除内存临时目录
    if [ -d "$memory_tmpdir" ]; then
        rm -rf "$memory_tmpdir" && echo "已清理内存目录: $memory_tmpdir"
    fi
}

# 注册退出清理钩子（不覆盖原退出码；INT/TERM 明确终止并清理）
trap cleanup EXIT
trap 'trap - EXIT; cleanup; exit 130' INT
trap 'trap - EXIT; cleanup; exit 143' TERM

# 初始化内存工作区
init_memory_space() {
    # 检查是否支持内存文件系统
    if [ ! -d "/dev/shm" ]; then
        echo -e "${COLOR_ERROR}错误：系统不支持内存临时文件系统(/dev/shm)！${COLOR_RESET}" >&2
        exit 1
    fi

    # 创建唯一临时目录
    if ! mkdir -p "$memory_tmpdir"; then
        echo -e "${COLOR_ERROR}无法创建内存临时目录！${COLOR_RESET}" >&2
        exit 1
    fi
    echo -e "${COLOR_TITLE}内存工作区已创建: ${memory_tmpdir}${COLOR_RESET}"
}

# 下载目录文件到内存
download_catalog() {
    if [ ! -f "$catalog_file" ]; then
        echo -e "${COLOR_TITLE}正在获取脚本目录到内存...${COLOR_RESET}"
        if ! curl -fsSL --connect-timeout 15 --retry 3 --retry-delay 1 --retry-connrefused \
             "${base_url}/cata.txt" -o "$catalog_file"; then
            echo -e "${COLOR_ERROR}错误：目录文件下载失败！${COLOR_RESET}" >&2
            exit 1
        fi
    fi
}

# 生成 curl 包装器（放内存目录并前置 PATH），让上游脚本内部的 curl 也带超时/重试；
# cdn 非空时把上游 GitHub / jsdelivr / ddsrem 请求一并重写走 CDN
make_curl_wrapper() {
    local bindir="$1" cdn="$2" real_curl="$3"
    mkdir -p "$bindir"
    cat > "$bindir/curl" <<WRAP
#!/bin/bash
args=()
for a in "\$@"; do
    case "\$a" in
        https://raw.githubusercontent.com/*|https://fastly.jsdelivr.net/*|https://ddsrem.com/*)
            args+=("${cdn}\$a") ;;
        *) args+=("\$a") ;;
    esac
done
exec "$real_curl" --connect-timeout 15 --retry 3 --retry-delay 1 --retry-connrefused "\${args[@]}"
WRAP
    chmod +x "$bindir/curl"
}

# 解析目录文件
parse_catalog() {
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ ^\*+$ ]]; then  # 注意这里加了反斜杠转义
            # 这是分割线（星号行）
            descriptions+=("$line")
            filenames+=("")  # 空文件名表示这是分割线
        elif [[ "$line" =~ [[:space:]] ]]; then
            # 这是正常的脚本条目
            desc="${line% *}"
            file="${line##* }"  # 这里保持不变
            descriptions+=("$desc")
            filenames+=("$file")
        fi
    done < "$catalog_file"
}

# 把内联项追加到菜单末尾（单独一段）
load_inline() {
    descriptions+=("**********************************************")
    filenames+=("")
    local i
    for i in "${!inline_keys[@]}"; do
        descriptions+=("${inline_descriptions[i]}")
        filenames+=("@inline/${inline_keys[i]}")
    done
}

# 执行内联项（不下载子脚本）
run_inline() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${COLOR_ERROR}内联脚本需要 root 权限，请用 sudo 或 root 运行 main.sh${COLOR_RESET}"
        return 1
    fi
    case "$1" in
        xiaoya)
            echo -e "\n${COLOR_TITLE}xiaoya：链接文件并运行第三方安装命令${COLOR_RESET}"
            # /docker_data/xiaoya 是源目录（token / folder_id 真实数据）
            # /etc/xiaoya 是真实目录，三个文件链接到源目录：
            #   上游容器只挂载 /etc/xiaoya:/data，文件软链接在容器内会断链，
            #   所以用硬链接（同 inode，容器内即真实文件，两侧写入互相同步）
            [[ -L /etc/xiaoya ]] && rm -f /etc/xiaoya   # 移除旧方案的整目录软链接（只删链接本身）
            mkdir -p /etc/xiaoya /docker_data/xiaoya
            local f
            for f in mytoken.txt myopentoken.txt temp_transfer_folder_id.txt; do
                if [[ -f /etc/xiaoya/$f && ! -L /etc/xiaoya/$f ]]; then
                    # 已是同一 inode（硬链接）则跳过
                    if [[ -f /docker_data/xiaoya/$f ]] &&
                       [[ "$(stat -c %i /etc/xiaoya/$f)" == "$(stat -c %i /docker_data/xiaoya/$f)" ]]; then
                        continue
                    fi
                    # /etc 侧有较新内容（例如上游改过 token）：同步回源目录
                    if [[ ! -f /docker_data/xiaoya/$f ]] || [[ /etc/xiaoya/$f -nt /docker_data/xiaoya/$f ]]; then
                        cp -f /etc/xiaoya/$f /docker_data/xiaoya/$f
                    fi
                fi
                if [[ ! -f /docker_data/xiaoya/$f ]]; then
                    echo -e "${COLOR_ERROR}警告：缺少 /docker_data/xiaoya/$f（且 /etc/xiaoya/$f 无法提供有效源），跳过${COLOR_RESET}"
                    continue
                fi
                if ! ln -f /docker_data/xiaoya/$f /etc/xiaoya/$f 2>/dev/null; then
                    # 跨文件系统无法硬链接：退化为复制并提示（两侧不再自动同步）
                    if cp -f /docker_data/xiaoya/$f /etc/xiaoya/$f 2>/dev/null; then
                        echo -e "${COLOR_ERROR}/etc 与 /docker_data 不在同一文件系统，$f 无法硬链接，已复制${COLOR_RESET}"
                    else
                        echo -e "${COLOR_ERROR}错误：$f 复制失败，请检查 /etc/xiaoya 与 /docker_data/xiaoya 权限${COLOR_RESET}"
                    fi
                fi
            done
            echo "已链接: mytoken.txt / myopentoken.txt / temp_transfer_folder_id.txt (/etc/xiaoya <-> /docker_data/xiaoya)"
            # 统一给外层与上游脚本内部所有 curl 加超时/重试，避免偶发 (28)/(35) 连接错误直接中断
            # 优先走本地代理 7890（外层下载 + 上游脚本内部的 curl 都经过代理）；
            # 本地代理不可用时回退 CDN，并把上游内部的 GitHub/jsdelivr/ddsrem 请求一并重写走 CDN
            local proxy="http://127.0.0.1:7890" script=""
            local wrapper_dir="${memory_tmpdir}/bin" real_curl
            real_curl="$(command -v curl)"
            make_curl_wrapper "$wrapper_dir" "" "$real_curl"
            if script="$(PATH="$wrapper_dir:$PATH" http_proxy="$proxy" https_proxy="$proxy" \
                        no_proxy="127.0.0.1,localhost" \
                        curl --insecure -fsSL https://ddsrem.com/xiaoya_install.sh)" && [[ -n "$script" ]]; then
                PATH="$wrapper_dir:$PATH" http_proxy="$proxy" https_proxy="$proxy" \
                    no_proxy="127.0.0.1,localhost" bash -c "$script"
            else
                local no_proxy_env=(env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u all_proxy -u ALL_PROXY)
                make_curl_wrapper "$wrapper_dir" "$CDN_PROXY" "$real_curl"
                if script="$(PATH="$wrapper_dir:$PATH" "${no_proxy_env[@]}" \
                            curl --insecure -fsSL "${CDN_PROXY}https://ddsrem.com/xiaoya_install.sh")" && [[ -n "$script" ]]; then
                    PATH="$wrapper_dir:$PATH" "${no_proxy_env[@]}" bash -c "$script"
                else
                    echo -e "${COLOR_ERROR}下载失败（本地代理 $proxy 与 CDN 均不可用）${COLOR_RESET}"
                    return 1
                fi
            fi
            ;;
        *)
            echo -e "${COLOR_ERROR}未知内联项：$1${COLOR_RESET}"
            return 1
            ;;
    esac
    echo -e "\n${COLOR_DIVIDER}═══════════════ 操作完成 ═══════════════${COLOR_RESET}"
}

# 打印分割线
print_divider() {
    echo -e "${COLOR_DIVIDER}===============================================${COLOR_RESET}"
}

# 显示用户界面
show_interface() {
    clear
    # 显示标题
    echo -e "${COLOR_TITLE}"
    print_divider
    echo "             全内存脚本平台"
    print_divider
    echo -e "${COLOR_RESET}"

    # 显示菜单项（分割线不占编号）
    menu_indices=()
    local n=0 i
    for i in "${!descriptions[@]}"; do
        if [[ -z "${filenames[i]}" ]]; then
            # 显示分割线（彩色）
            echo ""
            echo -e "${COLOR_DIVIDER}${descriptions[i]}${COLOR_RESET}"
            echo ""
        else
            n=$((n + 1))
            menu_indices+=("$i")
            printf "${COLOR_OPTION}%2d.${COLOR_RESET} ${COLOR_TITLE}%-30s${COLOR_RESET}\n" \
                   "$n" "${descriptions[i]}"
        fi
    done

    # 底部操作提示
    echo
    print_divider
    echo -en "${COLOR_INPUT}请输入序号选择脚本 (0 退出): ${COLOR_RESET}"
}

# 执行子脚本（完全内存操作）
run_script() {
    local index="${menu_indices[$(($1 - 1))]}"
    local name="${filenames[index]}"

    # 分割线（空文件名）不是菜单项，直接返回
    [[ -z "$name" ]] && return 0

    # 内联项：@inline/<key>，直接在主脚本执行，不下载
    if [[ "$name" == @inline/* ]]; then
        run_inline "${name#@inline/}"
        return 0
    fi

    local script_url="${base_url}/${filenames[index]}"
    local tmp_script="${memory_tmpdir}/${filenames[index]##*/}"  # 内存临时脚本
    
    echo -e "\n${COLOR_TITLE}正在获取 ${COLOR_OPTION}${filenames[index]}${COLOR_RESET}"
    if curl -fsSL --connect-timeout 15 --retry 3 --retry-delay 1 --retry-connrefused \
         "$script_url" -o "$tmp_script" && [[ -s "$tmp_script" ]]; then
        chmod +x "$tmp_script"
        
        # 定义一个函数用于处理换行符，避免代码重复
        convert_newlines() {
            local script_path=$1
            if grep -q $'\r' "$script_path"; then
                echo -e "${COLOR_TITLE}检测到Windows风格换行符，正在转换为Unix风格...${COLOR_RESET}"
                # 使用sed原地替换，删除所有回车符
                sed -i 's/\r//g' "$script_path"
                if [ $? -eq 0 ]; then
                    echo -e "${COLOR_TITLE}换行符转换成功。${COLOR_RESET}"
                else
                    echo -e "${COLOR_ERROR}换行符转换失败，尝试继续执行，但可能存在兼容性问题。${COLOR_RESET}"
                fi
            fi
        }

        # 根据后缀选择执行方式
        case "${filenames[index]##*.}" in
            sh) 
                convert_newlines "$tmp_script"
                bash "$tmp_script" 
                ;;
            py) 
                convert_newlines "$tmp_script"
                # 检查Python3是否安装
                if ! command -v python3 &> /dev/null; then
                    echo -e "${COLOR_ERROR}脚本需要Python3运行，但未检测到Python3。${COLOR_RESET}"
                    echo -en "${COLOR_INPUT}是否自动安装Python3？[Y/n]: ${COLOR_RESET}"
                    read -r answer
                    case "$answer" in
                        [Nn]*)
                            echo -e "${COLOR_ERROR}用户取消安装，返回主界面。${COLOR_RESET}"
                            return 1
                            ;;
                        *)
                            echo "正在尝试安装Python3..."
                            local install_cmd_prefix=""

                            if [ "$(id -u)" -ne 0 ]; then
                                if command -v sudo &> /dev/null; then
                                    install_cmd_prefix="sudo "
                                    echo -e "${COLOR_TITLE}检测到非root用户，将尝试使用 sudo 进行安装。${COLOR_RESET}"
                                else
                                    echo -e "${COLOR_ERROR}警告：当前用户不是root，且未检测到 'sudo' 命令。${COLOR_RESET}"
                                    echo -e "${COLOR_ERROR}无法自动安装Python3，请手动安装后重试。${COLOR_RESET}"
                                    return 1
                                fi
                            else
                                echo -e "${COLOR_TITLE}检测到root用户，将直接进行安装。${COLOR_RESET}"
                            fi

                            if command -v apt &> /dev/null; then
                                ${install_cmd_prefix}apt update && ${install_cmd_prefix}apt install -y python3 || {
                                    echo -e "${COLOR_ERROR}安装失败，请检查网络或权限。${COLOR_RESET}"
                                    return 1
                                }
                            elif command -v yum &> /dev/null; then
                                ${install_cmd_prefix}yum install -y python3 || {
                                    echo -e "${COLOR_ERROR}安装失败，请检查网络或权限。${COLOR_RESET}"
                                    return 1
                                }
                            elif command -v dnf &> /dev/null; then
                                ${install_cmd_prefix}dnf install -y python3 || {
                                    echo -e "${COLOR_ERROR}安装失败，请检查网络或权限。${COLOR_RESET}"
                                    return 1
                                }
                            elif command -v zypper &> /dev/null; then
                                ${install_cmd_prefix}zypper install -y python3 || {
                                    echo -e "${COLOR_ERROR}安装失败，请检查网络或权限。${COLOR_RESET}"
                                    return 1
                                }
                            else
                                echo -e "${COLOR_ERROR}无法检测到支持的包管理器 (apt, yum, dnf, zypper)，请手动安装Python3。${COLOR_RESET}"
                                return 1
                            fi
                            
                            if ! command -v python3 &> /dev/null; then
                                echo -e "${COLOR_ERROR}Python3安装失败，请手动安装。${COLOR_RESET}"
                                return 1
                            else
                                echo -e "${COLOR_TITLE}Python3安装成功！${COLOR_RESET}"
                            fi
                            ;;
                    esac
                fi
                python3 "$tmp_script"
                ;;
            *)  
                echo -e "${COLOR_ERROR}不支持的脚本格式！${COLOR_RESET}"
                ;;
        esac
    else
        echo -e "${COLOR_ERROR}脚本下载失败！${COLOR_RESET}"
    fi
    
    echo -e "\n${COLOR_DIVIDER}═══════════════ 操作完成 ═══════════════${COLOR_RESET}"
}

# 主程序
init_memory_space
download_catalog
parse_catalog
load_inline

# 主循环
while true; do
    show_interface
    
    # 输入验证
    while :; do
        read -r choice
        if [[ "$choice" =~ ^[0-9]+$ ]]; then
            if ((choice == 0)); then
                echo -e "\n${COLOR_TITLE}感谢使用，再见！${COLOR_RESET}"
                exit 0
            elif ((choice > 0 && choice <= ${#menu_indices[@]})); then
                break
            fi
        fi
        echo -en "\033[1A\033[K${COLOR_ERROR}无效输入，请重新输入: ${COLOR_RESET}"
    done

    run_script "$choice"
    read -rp "按回车键继续..."
done
