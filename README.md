# Nookey

面向 **Debian**（兼容 Ubuntu 及其他 OpenSSH Linux 系统）VPS 小鸡的 **SSH 密码 / 密钥登录可视化管理脚本**，附带 **Windows 一键无脑推公钥工具**。

安装完成后，在 Debian 终端任意位置敲下 `nookey` 即可一键唤起可视化菜单。

---

## 快速安装与使用

### 1. Debian 小鸡端：一键 `wget` 安装并启动（推荐）

```bash
wget -qO /usr/local/bin/nookey https://raw.githubusercontent.com/YuanquYuefu/Nookey/main/nookey.sh && chmod +x /usr/local/bin/nookey && nookey
```

或者下载到本地后执行（首次运行同样会自动安装 `nookey` 全局命令）：

```bash
wget -O nookey.sh https://raw.githubusercontent.com/YuanquYuefu/Nookey/main/nookey.sh && chmod +x nookey.sh && bash nookey.sh
```

> 首次运行完成后，之后只需在终端直接敲下：
> ```bash
> nookey
> ```
> 即可随时唤起管理菜单（非 root 用户会自动尝试 `sudo` 提权）。

---

### 2. Windows 本地一键无脑推公钥（免找文件、免复制粘贴）

因为小鸡里的 `.sh` 脚本无法直接访问你 Windows 电脑上的 `C:\` 盘，我们额外提供了同仓库的 Windows PowerShell 助手 `win-push.ps1`。

打开本地 **Windows PowerShell**，直接执行这一行：

```powershell
irm https://raw.githubusercontent.com/YuanquYuefu/Nookey/main/win-push.ps1 | iex
```

它会自动帮你完成全部流程：
1. **自动扫描本地 `~\.ssh\*.pub` 公钥**（如 `id_ed25519.pub`）；如果本机一把密钥都没有，按回车直接帮你本地生成一对 `Ed25519` 密钥（私钥永远只留在你的 Windows 上）。
2. **输入小鸡地址**：怎么顺手怎么输都行！支持纯 IP（如 `1.2.3.4`，会再询问端口回车默认 `22`）、`root@1.2.3.4:10000`、`root@1.2.3.4 -p 10000`、直接粘贴面板里的 `ssh root@1.2.3.4 -p 10000`、以及 `[IPv6]:端口`。
3. **自动推送公钥到小鸡**（仅需输一次当前密码），自动去重并修好 `~/.ssh` (`700`) 与 `authorized_keys` (`600`) 权限。
4. **自动实测免密登录是否成功**。
5. **自动联动打开小鸡的 `nookey` 菜单**（未安装会自动 `wget` 安装），进去直接选 `2. 关闭密码登录` 即可！

> **进阶省事**：如果你经常买新小鸡，可以在 Windows PowerShell 中把下面这行加到 `$PROFILE` 里，以后只需敲 `nookey-push root@1.2.3.4 -p 10000`：
> ```powershell
> Add-Content -Path $PROFILE -Value 'function nookey-push { & ([scriptblock]::Create((irm https://raw.githubusercontent.com/YuanquYuefu/Nookey/main/win-push.ps1))) @args }'
> ```

*(也同样支持在小鸡内通过菜单 `[5]` 手动粘贴 `.pub` 公钥，或使用 `ssh -A` Agent 转发自动导入。)*

---

## 核心特性

- **实时状态面板**：基于 `sshd -T` 读取真实生效配置，准确展示密码登录、密钥登录、Root 登录策略、SSH 端口及公钥数量。
- **全面兼容现代 Debian 10 / 11 / 12 / 13**：
  - 自动识别 `/etc/ssh/sshd_config.d/*.conf` drop-in 机制，通过高优先级文件 `00-nookey.conf` 生效，**彻底解决云主机 `50-cloud-init.conf` / `60-cloudimg-settings.conf` 覆盖配置导致修改无效的问题**。
  - 自动兼容旧版 Debian（无 `Include` 指令）的顶部托管区块写入，避免误入 `Match` 块。
  - 自动适配 Debian 12/13 的 `ssh.service` 与 `ssh.socket` 按需激活模式，以及 OpenSSH 8.7+ 的 `KbdInteractiveAuthentication` 关键字。
- **多重防失联安全保护**：
  - 关闭密码登录前，自动检查是否已配置有效 SSH 公钥，防止无公钥锁死服务器；并自动开启 `PubkeyAuthentication`。
  - 禁止在密码登录已关闭时关闭密钥登录。
  - 开启密码登录时，自动检查 `PermitRootLogin` 及密码是否已设置，按需一键放行并引导 `passwd`。
  - 每次修改前自动备份配置，写入后强制执行 `sshd -t` 语法校验，**校验失败自动回滚**；重载后通过 `sshd -T` 二次确认真实生效。
- **本地公钥安全导入与管理**：
  - 支持 Windows 一键自动推送（`win-push.ps1`）、SSH Agent 转发自动导入、手动粘贴 `.pub` 公钥（拦截误粘私钥 + `ssh-keygen -lf` 校验 + 自动去重）。
  - 自动修复 `~/.ssh` (`700`) 与 `authorized_keys` (`600`) 权限及属主。
- **配置备份、回滚、自更新与卸载**：保留首次修改前的原始快照，随时一键回滚；菜单内支持一键从 GitHub 更新或卸载。

---

## 菜单预览

```text
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Nookey v1.0.0  — Debian SSH 密码/密钥登录管理工具
  仓库: https://github.com/YuanquYuefu/Nookey
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  系统环境 : Debian GNU/Linux 12 (bookworm) | OpenSSH_9.2p1
  SSH 端口 : 22  | 配置模式: drop-in (00-nookey.conf)
────────────────────────────────────────────────────────────
  密码登录 (Password) : ○ 已关闭
  密钥登录 (Pubkey)   : ● 已开启
  Root 登录策略       : 仅允许密钥 (prohibit-password)
  公钥状态 (root)     : 已配置 1 把公钥
────────────────────────────────────────────────────────────
  【登录方式开关】
   1. 开启密码登录         (允许密码认证并按需放行 Root)
   2. 关闭密码登录         (切换仅密钥登录，内置防失联校验)
   3. 开启密钥登录         (启用公钥认证并校准 .ssh 权限)
   4. 关闭密钥登录         (禁用公钥认证，自动校验密码登录)

  【公钥与账户管理】
   5. 添加 SSH 公钥        (粘贴本地生成的 .pub 公钥并校验权限)
   6. 查看 / 删除已授权公钥
   7. Root 登录策略 / 修改密码 / 切换用户

  【备份与工具】
   8. 配置查看 / 备份与一键回滚
   9. 更新 Nookey 脚本
  10. 卸载 Nookey
   0. 退出菜单
────────────────────────────────────────────────────────────
```

---

## 命令行快捷参数

```bash
nookey                  # 打开交互式可视化管理菜单
nookey status           # 直接打印当前 SSH 登录生效状态
nookey add-key [公钥]   # 添加 SSH 公钥（支持参数或管道 stdin）
nookey update           # 从 GitHub 更新到最新版本
nookey uninstall        # 卸载 Nookey 快捷命令
nookey -v               # 查看版本号
nookey -h               # 查看帮助信息
```

---

## 注意事项

- 每次修改 SSH 登录配置后，**请勿立即关闭当前 SSH 窗口**，建议新开一个终端窗口测试登录成功后再断开旧连接。
- 首次修改配置时，原始 SSH 配置会自动保存在 `/etc/ssh/.nookey-backups/initial`，可在菜单 `[8]` 中随时一键恢复。
