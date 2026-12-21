# IoT Ubuntu VM 操作速查手册

路径自动根据当前脚本所在的 USB/SSD 挂载点识别（换电脑或换挂载路径无需改脚本）。

## 文件说明

| 文件 / 目录 | 作用 |
|---|---|
| `start-iot-usb-vm.sh` | 启动 Ubuntu VM（默认 `8 vCPU` / `10240 MiB RAM` / SSH 端口 `2229`） |
| `snapshot.sh` | 快照管理（存档 / 读档 / 一键恢复出厂） |
| `install-iot-usb-vm.sh` | 仅在 `iot-ubuntu-cloud-vm/` 不存在时从零下载镜像建新 VM（平时无需再跑） |
| `iot-ubuntu-cloud-vm/` | VM 磁盘（`ubuntu-disk.qcow2`）、配置与缓存的官方裸镜像 |

---

## 1. 日常启动、登录与关机

**启动 VM**（宿主机终端进入本脚本所在目录，保持该窗口开启）：
```bash
cd /path/to/helin_vm_iot_latest
bash start-iot-usb-vm.sh
```

**SSH 登录 VM**（宿主机另开终端）：
```bash
# 普通登录
ssh -p 2229 iot@127.0.0.1

# 推荐：带上 -A 转发宿主机 SSH Key，可直接 clone 42 Intra 和 GitHub
ssh -A -p 2229 iot@127.0.0.1
```

**安全关机**（在 VM 内部执行）：
```bash
sudo poweroff
```

---

## 2. 快照管理（游戏存档 / 读档）

> ⚠️ 所有快照操作（除 `list` 外）都必须**先在 VM 内执行 `sudo poweroff` 关机**。

```bash
./snapshot.sh list                    # 查看已有快照
./snapshot.sh create clean            # 存档：把当前状态存为 clean
./snapshot.sh create ready-for-eval   # 存档：把配好答辩的状态存为 ready-for-eval
./snapshot.sh restore clean           # 读档：1 秒回到 clean 状态
./snapshot.sh delete clean            # 删除指定快照
```

*(打快照不会锁死虚拟机：平时正常开机修改都会照常保存，只有手动 `restore` 时才会回档。)*

---

## 3. 一键恢复成全新干净出厂态（Factory Reset）

无需重新下载镜像，直接用本地缓存的 Ubuntu 24.04 裸镜像重建干净盘（预装 `vagrant` + `virtualbox`）：

```bash
# 1. 先在 VM 内 sudo poweroff 关机，宿主机执行（输入 RESET 确认）：
./snapshot.sh factory-reset

# 2. 启动 VM
bash start-iot-usb-vm.sh

# 3. 宿主机清掉旧 SSH 指纹后登录，等待首次初始化装完 Vagrant + VirtualBox
ssh-keygen -f "$HOME/.ssh/known_hosts" -R '[127.0.0.1]:2229'
ssh -p 2229 iot@127.0.0.1
cloud-init status --wait
vagrant --version && VBoxManage --version

# 4. 关机打一个 clean 档，以后 1 秒回档不用再等 cloud-init
sudo poweroff
# (宿主机执行) ./snapshot.sh create clean
```

---

## 4. 常见问题速查

- **SSH 报 `REMOTE HOST IDENTIFICATION HAS CHANGED`**（重置 VM 后出现）：
  ```bash
  ssh-keygen -f "$HOME/.ssh/known_hosts" -R '[127.0.0.1]:2229'
  ```
- **在 VM 里跑 p1 / p2 时省内存**（避免同时跑 GitLab + 2 台 VirtualBox 吃紧）：
  ```bash
  k3d cluster stop iot     # 演示 p1/p2 前暂停（保留所有数据）
  k3d cluster start iot    # 演示 p3/bonus 时秒恢复
  ```
- **VirtualBox 报 `can't operate in VMX root mode`**（在 VM 内卸载冲突的 KVM 模块）：
  ```bash
  sudo modprobe -r kvm_intel 2>/dev/null || sudo modprobe -r kvm_amd 2>/dev/null || true
  ```
- **修改已有 VM 的内存**（已安装过的 VM 会优先读取 `iot-ubuntu-cloud-vm/ram-mb`）：
  ```bash
  echo 10240 > iot-ubuntu-cloud-vm/ram-mb        # 永久修改（关机后重启生效）
  IOT_VM_RAM_MB=10240 bash start-iot-usb-vm.sh   # 仅本次启动覆盖
  ```
- **从宿主机浏览器访问 VM 里的 GitLab（8180 端口）**：
  ```bash
  ssh -N -p 2229 -L 8180:127.0.0.1:8180 iot@127.0.0.1
  ```
