#!/bin/bash
# OpenVPN客户端管理脚本 - 修复密码问题版

# 配置变量
OPENVPN_DIR="/etc/openvpn/server"
EASYRSA_DIR="/etc/openvpn/easy-rsa"
CERT_DIR="${OPENVPN_DIR}/server_certs"
CLIENT_DIR="/etc/openvpn/clients"
SERVER_IP="CHANGE_ME_OPENVPN_PUBLIC_IP"
CRL_FILE="${CERT_DIR}/crl.pem"
OPENVPN_SERVICE="openvpn-server@server"

# 颜色输出
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
msg() { echo -e "${2:-$GREEN}$1${NC}"; }
error() { msg "$1" $RED; }
warn() { msg "$1" $YELLOW; }
info() { msg "$1" $BLUE; }

# 检查权限并创建目录
[[ $EUID -ne 0 ]] && { error "需要root权限"; exit 1; }
mkdir -p "$CERT_DIR" "$CLIENT_DIR"

# 重启 OpenVPN 服务
restart_openvpn() {
    info "重启 OpenVPN 服务以使 CRL 生效..."
    
    # 尝试不同的服务名称
    local service_names=(
        "openvpn-server@server"
        "openvpn@server"
        "openvpn"
    )
    
    local restarted=false
    for svc in "${service_names[@]}"; do
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            systemctl restart "$svc" &>/dev/null
            if [[ $? -eq 0 ]]; then
                msg "✅ OpenVPN 服务已重启 ($svc)" $GREEN
                restarted=true
                break
            fi
        fi
    done
    
    if [[ "$restarted" == false ]]; then
        warn "⚠️  无法自动重启 OpenVPN 服务"
        warn "请手动执行: systemctl restart openvpn-server@server"
        warn "或者: systemctl restart openvpn@server"
    fi
}

# 检查 CRL 配置
check_crl_config() {
    local server_conf="/etc/openvpn/server/server.conf"
    
    if [[ ! -f "$server_conf" ]]; then
        server_conf="/etc/openvpn/server.conf"
    fi
    
    if [[ -f "$server_conf" ]]; then
        if ! grep -q "^crl-verify" "$server_conf"; then
            warn "⚠️  警告: OpenVPN 配置文件中未启用 CRL 验证"
            warn "请在 $server_conf 中添加以下行:"
            warn "  crl-verify ${CRL_FILE}"
            return 1
        fi
    fi
    return 0
}

# 创建基础配置
create_base_config() {
    local base="${CLIENT_DIR}/base.conf"
    mkdir -p "$(dirname "$base")"
    [[ -f "$base" ]] && return

    cat > "$base" << EOF
client
dev tun
proto udp
remote $SERVER_IP 1194
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
data-ciphers AES-256-GCM:AES-128-GCM
verb 3
key-direction 1
EOF
}

# 生成随机密码
generate_password() {
    openssl rand -base64 16 | tr -d "=+/" | cut -c1-16
}

# 生成证书 - 使用临时文件传递密码
gen_cert_with_password() {
    local client=$1
    local password=$2
    local temp_pass_file=$(mktemp)
    
    # 将密码写入临时文件
    echo "$password" > "$temp_pass_file"
    echo "$password" >> "$temp_pass_file"
    
    cd "$EASYRSA_DIR" || { error "无法进入 $EASYRSA_DIR"; rm -f "$temp_pass_file"; return 1; }

    info "生成加密私钥和证书请求..."
    
    # 使用临时文件作为输入
    ./easyrsa gen-req "$client" < "$temp_pass_file" &>/dev/null
    
    if [[ $? -ne 0 ]]; then
        error "生成证书请求失败"
        rm -f "$temp_pass_file"
        return 1
    fi
    
    # 清理临时文件
    rm -f "$temp_pass_file"
    
    # 签署证书
    info "签署客户端证书..."
    ./easyrsa sign-req client "$client" << EOF &>/dev/null
yes
EOF

    if [[ $? -ne 0 ]]; then
        error "签署证书失败"
        return 1
    fi

    # 验证私钥是否真的加密
    if openssl rsa -in "pki/private/${client}.key" -noout -passin pass:"$password" &>/dev/null; then
        msg "✅ 私钥加密成功，密码验证通过" $GREEN
    else
        error "⚠️ 警告：私钥密码验证失败！"
        return 1
    fi

    return 0
}

# 生成证书 - 无密码版本
gen_cert_no_password() {
    local client=$1
    
    cd "$EASYRSA_DIR" || { error "无法进入 $EASYRSA_DIR"; return 1; }

    info "生成无密码保护的私钥..."
    
    # 使用 nopass 选项
    ./easyrsa gen-req "$client" nopass << EOF &>/dev/null
$client
EOF

    if [[ $? -ne 0 ]]; then
        error "生成证书请求失败"
        return 1
    fi

    # 签署证书
    info "签署客户端证书..."
    ./easyrsa sign-req client "$client" << EOF &>/dev/null
yes
EOF

    if [[ $? -ne 0 ]]; then
        error "签署证书失败"
        return 1
    fi

    return 0
}

# 生成证书主函数
gen_cert() {
    local client=$1
    local password=$2

    if [[ -n "$password" ]]; then
        info "为客户端 $client 生成带密码保护的证书..."
        gen_cert_with_password "$client" "$password"
    else
        info "为客户端 $client 生成无密码证书..."
        gen_cert_no_password "$client"
    fi

    if [[ $? -ne 0 ]]; then
        return 1
    fi

    # 复制到统一证书目录
    cp "$EASYRSA_DIR/pki/issued/${client}.crt" "$CERT_DIR/"
    cp "$EASYRSA_DIR/pki/private/${client}.key" "$CERT_DIR/"
    chmod 644 "$CERT_DIR/${client}.crt"
    chmod 600 "$CERT_DIR/${client}.key"
    
    msg "证书生成完成"
    return 0
}

# 创建客户端文件夹
create_client_folder() {
    local client=$1
    local password=$2
    local dir="$CLIENT_DIR/$client"
    mkdir -p "$dir"

    # 复制证书文件
    cp "$CERT_DIR/ca.crt" "$dir/"
    cp "$CERT_DIR/${client}.crt" "$dir/"
    cp "$CERT_DIR/${client}.key" "$dir/"
    cp "$CERT_DIR/ta.key" "$dir/"
    chmod 644 "$dir"/*.crt "$dir/ta.key"
    chmod 600 "$dir/${client}.key"

    # 基础配置内容
    local base_config=$(cat "$CLIENT_DIR/base.conf")

    # 生成一体化配置（不使用 askpass，让客户端自动检测）
    {
        echo "$base_config"
        echo '<ca>'
        cat "$dir/ca.crt"
        echo '</ca>'
        echo '<cert>'
        cat "$dir/${client}.crt"
        echo '</cert>'
        echo '<key>'
        cat "$dir/${client}.key"
        echo '</key>'
        echo '<tls-auth>'
        cat "$dir/ta.key"
        echo '</tls-auth>'
    } > "$dir/${client}.ovpn"

    # 如果有密码，创建额外的配置和文件
    if [[ -n "$password" ]]; then
        # 创建密码文件
        echo "$password" > "$dir/password"
        chmod 600 "$dir/password"
        
        # 创建自动连接配置（Windows/Linux 通用）
        {
            echo "$base_config"
            echo "askpass password"  # 从 password 文件读取
            echo '<ca>'
            cat "$dir/ca.crt"
            echo '</ca>'
            echo '<cert>'
            cat "$dir/${client}.crt"
            echo '</cert>'
            echo '<key>'
            cat "$dir/${client}.key"
            echo '</key>'
            echo '<tls-auth>'
            cat "$dir/ta.key"
            echo '</tls-auth>'
        } > "$dir/${client}-auto.ovpn"
        
        # 创建说明文件
        cat > "$dir/README.txt" << EOF
================================
OpenVPN 客户端配置说明
================================
客户端名称: $client
服务器地址: $SERVER_IP:1194
生成时间: $(date '+%Y-%m-%d %H:%M:%S')

私钥密码: $password

配置文件说明:
1. ${client}.ovpn 
   - 推荐使用
   - 连接时会提示输入密码
   - 输入上面显示的密码即可

2. ${client}-auto.ovpn
   - 自动连接版本
   - 需要 password 文件在同一目录
   - 适合脚本自动化连接

使用方法:
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Windows:
  1. 安装 OpenVPN GUI
  2. 将 ${client}.ovpn 放到 OpenVPN config 目录
  3. 右键点击托盘图标连接
  4. 输入密码: $password

Linux/Mac:
  sudo openvpn --config ${client}.ovpn
  # 提示时输入密码: $password

自动连接（需要 password 文件）:
  sudo openvpn --config ${client}-auto.ovpn

验证私钥密码:
  openssl rsa -in ${client}.key -passin pass:$password -noout
  
================================
重要提示:
- 请妥善保管密码
- 不要分享 password 文件
- 建议只分发 ${client}.ovpn
================================
EOF
        chmod 600 "$dir/README.txt"
        
        warn "密码已保存到: $dir/password 和 $dir/README.txt"
        info "创建了以下文件:"
        info "  ✅ ${client}.ovpn - 手动输入密码（推荐分发）"
        info "  ✅ ${client}-auto.ovpn - 自动连接（本地使用）"
        info "  ✅ password - 密码文件"
        info "  ✅ README.txt - 使用说明"
    else
        info "配置文件: ${client}.ovpn (无密码保护)"
    fi

    msg "客户端文件夹创建完成: $dir"
}

# 添加客户端
add_client() {
    local client=$1
    local password_option=$2

    [[ -z "$client" ]] && { error "请提供客户端名称"; return 1; }

    # 验证客户端名称
    if [[ ! "$client" =~ ^[a-zA-Z0-9_-]+$ ]]; then
        error "客户端名称只能包含字母、数字、下划线和连字符"
        return 1
    fi

    local dir="$CLIENT_DIR/$client"
    if [[ -d "$dir" ]]; then
        warn "客户端 $client 已存在，是否覆盖？(y/N)"
        read -n 1 -r
        echo
        [[ ! $REPLY =~ ^[Yy]$ ]] && return 0
        
        # 彻底清理旧文件
        info "清理旧文件..."
        rm -rf "$dir"
        cd "$EASYRSA_DIR" 2>/dev/null
        rm -f "pki/issued/${client}.crt" "pki/private/${client}.key" "pki/reqs/${client}.req"
        rm -f "$CERT_DIR/${client}.crt" "$CERT_DIR/${client}.key"
    fi

    # 确定是否使用密码
    local use_password="no"
    local password=""

    if [[ "$password_option" == "-p" || "$password_option" == "--password" ]]; then
        use_password="yes"
        password=$(generate_password)
        info "✅ 将生成密码保护的证书"
        warn "自动生成的密码: $password"
    elif [[ "$password_option" == "-n" || "$password_option" == "--no-password" ]]; then
        use_password="no"
        info "将生成无密码保护的证书"
    else
        info "是否需要密码保护私钥？(Y/n)"
        read -n 1 -r
        echo
        # 默认使用密码（按回车或 Y）
        if [[ -z "$REPLY" || $REPLY =~ ^[Yy]$ ]]; then
            use_password="yes"
            
            info "密码设置: [1] 自动生成 (推荐)  [2] 手动输入"
            read -n 1 -r choice
            echo
            
            if [[ "$choice" == "2" ]]; then
                read -sp "请输入密码 (至少8位): " password
                echo
                read -sp "确认密码: " password_confirm
                echo
                
                if [[ "$password" != "$password_confirm" ]]; then
                    error "两次密码不一致"
                    return 1
                fi
                
                if [[ ${#password} -lt 8 ]]; then
                    error "密码长度至少8位"
                    return 1
                fi
            else
                password=$(generate_password)
                warn "自动生成的密码: $password"
            fi
        else
            info "将生成无密码保护的证书"
        fi
    fi

    # 生成证书
    gen_cert "$client" "$password"
    if [[ $? -ne 0 ]]; then
        error "证书生成失败，清理临时文件..."
        rm -rf "$dir"
        cd "$EASYRSA_DIR" 2>/dev/null
        rm -f "pki/issued/${client}.crt" "pki/private/${client}.key" "pki/reqs/${client}.req"
        return 1
    fi

    # 创建客户端文件夹
    create_client_folder "$client" "$password"
    
    echo
    msg "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" $GREEN
    msg "✅ 客户端 $client 添加完成！" $GREEN
    msg "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" $GREEN

    if [[ -n "$password" ]]; then
        echo
        warn "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        warn "🔑 私钥密码: $password"
        warn "📁 配置目录: $dir"
        warn "📄 配置文件: ${client}.ovpn"
        warn "📖 使用说明: README.txt"
        warn ""
        warn "快速测试密码:"
        warn "  cd $dir"
        warn "  openssl rsa -in ${client}.key -passin pass:$password -noout"
        warn "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo
    else
        echo
        info "📁 配置目录: $dir"
        info "📄 配置文件: ${client}.ovpn"
        echo
    fi
}

# 删除客户端
remove_client() {
    local client=$1
    local skip_confirm=$2  # 用于批量删除时跳过确认
    
    [[ -z "$client" ]] && { error "请提供客户端名称"; return 1; }
    [[ ! -d "$CLIENT_DIR/$client" ]] && { error "客户端不存在"; return 1; }

    if [[ "$skip_confirm" != "skip" ]]; then
        warn "确认删除客户端 $client？此操作不可恢复！(y/N)"
        read -n 1 -r
        echo
        [[ ! $REPLY =~ ^[Yy]$ ]] && return 0
    fi

    echo
    info "开始删除客户端 $client..."
    
    # 吊销证书并更新 CRL
    if [[ -f "$EASYRSA_DIR/pki/issued/${client}.crt" ]]; then
        info "正在吊销证书..."
        cd "$EASYRSA_DIR" || { error "无法进入 $EASYRSA_DIR"; return 1; }
        
        # 吊销证书
        ./easyrsa revoke "$client" << EOF &>/dev/null
yes
EOF
        
        if [[ $? -eq 0 ]]; then
            msg "✅ 证书已吊销" $GREEN
        else
            warn "证书吊销可能失败，继续执行..."
        fi
        
        # 生成新的 CRL
        info "正在生成新的证书吊销列表 (CRL)..."
        ./easyrsa gen-crl &>/dev/null
        
        if [[ $? -eq 0 ]]; then
            # 确保 CRL 文件复制到正确位置
            cp -f "pki/crl.pem" "${CRL_FILE}"
            chmod 644 "${CRL_FILE}"
            msg "✅ CRL 已更新: ${CRL_FILE}" $GREEN
        else
            error "CRL 生成失败"
        fi
    else
        warn "证书文件不存在，跳过吊销步骤"
    fi

    # 删除文件
    info "正在删除客户端文件..."
    rm -rf "$CLIENT_DIR/$client"
    rm -f "$CERT_DIR/${client}.crt" "$CERT_DIR/${client}.key"
    rm -f "$EASYRSA_DIR/pki/issued/${client}.crt"
    rm -f "$EASYRSA_DIR/pki/private/${client}.key"
    rm -f "$EASYRSA_DIR/pki/reqs/${client}.req"

    echo
    msg "✅ 客户端 $client 已删除并吊销证书" $GREEN
    
    if [[ "$skip_confirm" != "skip" ]]; then
        # 重启 OpenVPN 服务以使 CRL 生效
        echo
        restart_openvpn
        
        echo
        info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        info "注意事项:"
        info "1. 客户端证书已被吊销"
        info "2. CRL 文件已更新: ${CRL_FILE}"
        info "3. OpenVPN 服务已重启"
        info "4. 该客户端将无法再次连接"
        info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    fi
}

# 批量删除所有客户端
remove_all_clients() {
    echo
    msg "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" $RED
    warn "⚠️  危险操作：清空所有客户端"
    msg "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" $RED
    echo
    
    # 统计客户端数量
    local total=0
    if [[ -d "$CLIENT_DIR" ]]; then
        for dir in "$CLIENT_DIR"/*; do
            [[ ! -d "$dir" ]] && continue
            ((total++))
        done
    fi
    
    if [[ $total -eq 0 ]]; then
        info "没有找到任何客户端"
        return 0
    fi
    
    warn "发现 $total 个客户端，将全部删除并吊销证书！"
    echo
    
    # 显示客户端列表
    info "将要删除的客户端："
    for dir in "$CLIENT_DIR"/*; do
        [[ ! -d "$dir" ]] && continue
        local name=$(basename "$dir")
        echo "  - $name"
    done
    
    echo
    error "此操作不可恢复！"
    warn "请输入 'YES' (大写) 确认删除所有客户端："
    read -r confirm
    
    if [[ "$confirm" != "YES" ]]; then
        info "操作已取消"
        return 0
    fi
    
    echo
    info "开始批量删除客户端..."
    echo
    
    local success=0
    local failed=0
    
    # 遍历并删除所有客户端
    for dir in "$CLIENT_DIR"/*; do
        [[ ! -d "$dir" ]] && continue
        
        local client=$(basename "$dir")
        info "[$((success + failed + 1))/$total] 删除客户端: $client"
        
        # 吊销证书
        if [[ -f "$EASYRSA_DIR/pki/issued/${client}.crt" ]]; then
            cd "$EASYRSA_DIR" || continue
            ./easyrsa revoke "$client" << EOF &>/dev/null
yes
EOF
            if [[ $? -eq 0 ]]; then
                echo "  ✅ 证书已吊销"
                ((success++))
            else
                warn "  ⚠️  证书吊销失败"
                ((failed++))
            fi
        else
            ((success++))
        fi
        
        # 删除文件
        rm -rf "$dir"
        rm -f "$CERT_DIR/${client}.crt" "$CERT_DIR/${client}.key"
        rm -f "$EASYRSA_DIR/pki/issued/${client}.crt"
        rm -f "$EASYRSA_DIR/pki/private/${client}.key"
        rm -f "$EASYRSA_DIR/pki/reqs/${client}.req"
        
        echo
    done
    
    # 生成最终的 CRL
    info "生成最终的证书吊销列表..."
    cd "$EASYRSA_DIR" || { error "无法进入 $EASYRSA_DIR"; return 1; }
    ./easyrsa gen-crl &>/dev/null
    
    if [[ $? -eq 0 ]]; then
        cp -f "pki/crl.pem" "${CRL_FILE}"
        chmod 644 "${CRL_FILE}"
        msg "✅ CRL 已更新: ${CRL_FILE}" $GREEN
    else
        error "CRL 生成失败"
    fi
    
    echo
    msg "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" $GREEN
    msg "批量删除完成！" $GREEN
    msg "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" $GREEN
    echo
    info "统计信息："
    info "  成功: $success 个"
    [[ $failed -gt 0 ]] && warn "  失败: $failed 个"
    echo
    
    # 重启服务
    restart_openvpn
    
    echo
    msg "✅ 所有客户端已清空，证书已吊销，服务已重启" $GREEN
    info "旧客户端将无法再次连接"
}

# 列出客户端
list_clients() {
    msg "客户端列表:" $YELLOW
    echo
    [[ ! -d "$CLIENT_DIR" ]] && { warn "无客户端"; return; }

    local total=0
    local protected=0
    
    printf "%-20s %-12s %-12s %-12s %-10s\n" "客户端名称" "配置文件" "证书状态" "密码保护" "状态"
    printf "%-20s %-12s %-12s %-12s %-10s\n" "----------" "--------" "--------" "--------" "----"
    
    for dir in "$CLIENT_DIR"/*; do
        [[ ! -d "$dir" ]] && continue
        
        local name=$(basename "$dir")
        local config="❌"
        local cert="❌"
        local has_password="❌"
        local status="异常"
        
        ((total++))

        [[ -f "$dir/${name}.ovpn" ]] && config="✅"
        
        # 检查私钥是否真的加密
        if [[ -f "$dir/${name}.key" ]]; then
            if openssl rsa -in "$dir/${name}.key" -noout -passin pass:"" 2>/dev/null; then
                has_password="无"
            else
                has_password="✅ 有"
                ((protected++))
            fi
        fi

        if [[ -f "$dir/ca.crt" && -f "$dir/${name}.crt" && -f "$dir/${name}.key" && -f "$dir/ta.key" ]]; then
            cert="✅"
            status="正常"
        fi

        printf "%-20s %-12s %-12s %-12s %-10s\n" "$name" "$config" "$cert" "$has_password" "$status"
    done
    
    echo
    info "总计: $total 个客户端 | 密码保护: $protected 个"
}

# 显示客户端信息
show_client_info() {
    local client=$1
    [[ -z "$client" ]] && { error "请提供客户端名称"; return 1; }
    [[ ! -d "$CLIENT_DIR/$client" ]] && { error "客户端不存在"; return 1; }

    local dir="$CLIENT_DIR/$client"
    
    if [[ -f "$dir/README.txt" ]]; then
        cat "$dir/README.txt"
    else
        echo
        msg "客户端: $client" $YELLOW
        echo "目录: $dir"
        echo "配置: ${client}.ovpn"
        if [[ -f "$dir/${client}.key" ]]; then
            if openssl rsa -in "$dir/${client}.key" -noout -passin pass:"" 2>/dev/null; then
                warn "私钥: 无密码保护"
            else
                info "私钥: 已加密"
                if [[ -f "$dir/password" ]]; then
                    local pwd=$(cat "$dir/password")
                    echo "密码: $pwd"
                fi
            fi
        fi
        echo
    fi
}

# 测试密码
test_password() {
    local client=$1
    [[ -z "$client" ]] && { error "请提供客户端名称"; return 1; }
    
    local key_file="$CLIENT_DIR/$client/${client}.key"
    [[ ! -f "$key_file" ]] && { error "私钥文件不存在"; return 1; }

    # 检查是否加密
    if openssl rsa -in "$key_file" -noout -passin pass:"" 2>/dev/null; then
        info "私钥没有密码保护"
        return 0
    fi

    # 如果有密码文件，先尝试
    local pass_file="$CLIENT_DIR/$client/password"
    if [[ -f "$pass_file" ]]; then
        local saved_pwd=$(cat "$pass_file")
        info "使用保存的密码测试..."
        if openssl rsa -in "$key_file" -passin pass:"$saved_pwd" -noout 2>/dev/null; then
            msg "✅ 密码正确: $saved_pwd" $GREEN
            return 0
        else
            warn "保存的密码无效"
        fi
    fi

    # 手动输入测试
    info "请输入密码进行测试:"
    read -sp "密码: " test_pwd
    echo

    if openssl rsa -in "$key_file" -passin pass:"$test_pwd" -noout 2>/dev/null; then
        msg "✅ 密码正确" $GREEN
    else
        error "❌ 密码错误"
        return 1
    fi
}

# 检查系统配置
check_system() {
    echo
    msg "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" $YELLOW
    msg "OpenVPN 系统配置检查" $YELLOW
    msg "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" $YELLOW
    echo
    
    # 检查目录
    info "1. 检查目录结构..."
    local dirs=("$OPENVPN_DIR" "$EASYRSA_DIR" "$CERT_DIR" "$CLIENT_DIR")
    for dir in "${dirs[@]}"; do
        if [[ -d "$dir" ]]; then
            msg "  ✅ $dir" $GREEN
        else
            error "  ❌ $dir (不存在)"
        fi
    done
    echo
    
    # 检查 CRL 文件
    info "2. 检查 CRL 文件..."
    if [[ -f "${CRL_FILE}" ]]; then
        msg "  ✅ CRL 文件存在: ${CRL_FILE}" $GREEN
        local crl_date=$(stat -c %y "${CRL_FILE}" 2>/dev/null | cut -d. -f1)
        info "     最后更新: $crl_date"
    else
        error "  ❌ CRL 文件不存在: ${CRL_FILE}"
        warn "     需要先删除一个客户端来生成 CRL"
    fi
    echo
    
    # 检查 OpenVPN 配置
    info "3. 检查 OpenVPN 配置..."
    check_crl_config
    if [[ $? -eq 0 ]]; then
        msg "  ✅ CRL 验证已启用" $GREEN
    else
        echo
        error "  ❌ CRL 验证未启用！"
        echo
        warn "  修复方法："
        warn "  1. 编辑 OpenVPN 服务器配置文件"
        warn "     vim /etc/openvpn/server/server.conf"
        warn "  2. 添加以下行："
        warn "     crl-verify ${CRL_FILE}"
        warn "  3. 重启服务："
        warn "     systemctl restart openvpn-server@server"
    fi
    echo
    
    # 检查 OpenVPN 服务状态
    info "4. 检查 OpenVPN 服务状态..."
    local service_names=(
        "openvpn-server@server"
        "openvpn@server"
        "openvpn"
    )
    
    local found=false
    for svc in "${service_names[@]}"; do
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            msg "  ✅ $svc - 运行中" $GREEN
            found=true
            break
        fi
    done
    
    if [[ "$found" == false ]]; then
        warn "  ⚠️  OpenVPN 服务未运行"
    fi
    
    echo
    msg "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" $YELLOW
}

# 帮助信息
show_help() {
    cat << EOF

OpenVPN 客户端管理工具
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

用法: $0 [命令] [选项] [客户端名]

命令:
  add <名称> [选项]    添加客户端
    -p, --password     强制使用密码保护
    -n, --no-password  强制不使用密码
    (默认会询问)
                               
  remove <名称>        删除客户端并吊销证书（自动重启服务）
  clear-all            🔥 清空所有客户端并吊销全部证书
  list                 列出所有客户端
  info <名称>          显示客户端信息和密码
  test <名称>          测试客户端密码
  check                检查系统配置和 CRL 状态

示例:
  $0 add client1           # 询问是否需要密码（默认是）
  $0 add client2 -p        # 强制生成密码保护
  $0 add client3 -n        # 强制无密码
  $0 remove client1        # 删除单个客户端
  $0 clear-all             # 清空所有客户端（需输入 YES 确认）
  $0 info client1          # 查看配置和密码
  $0 test client1          # 测试密码
  $0 list                  # 列出所有客户端
  $0 check                 # 检查系统配置

配置文件位置:
  $CLIENT_DIR/[客户端名]/
  
CRL 文件位置:
  ${CRL_FILE}
  
密码问题排查:
  1. 测试密码: $0 test <客户端名>
  2. 查看密码: cat $CLIENT_DIR/<客户端名>/password
  3. 验证加密: openssl rsa -in <key文件> -noout
  
重要说明:
  - 删除客户端后会自动重启 OpenVPN 服务
  - 确保服务器配置中启用了 crl-verify
  - 使用 check 命令验证配置
  - clear-all 会吊销所有证书并重启服务
  
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
EOF
}

# 主函数
main() {
    create_base_config
    
    case "${1:-help}" in
        add)
            add_client "$2" "$3"
            ;;
        remove|rm|del)
            remove_client "$2"
            ;;
        clear-all|clear|removeall|reset)
            remove_all_clients
            ;;
        list|ls)
            list_clients
            ;;
        info|show|password|pwd)
            show_client_info "$2"
            ;;
        test)
            test_password "$2"
            ;;
        check|status)
            check_system
            ;;
        help|--help|-h|"")
            show_help
            ;;
        *)
            error "未知命令: $1"
            echo
            show_help
            ;;
    esac
}

main "$@"

