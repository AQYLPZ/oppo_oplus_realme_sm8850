# 米系 6.12 GKI 内核自动化构建（云端 Actions + WSL2 本地极速编译）

基于 `cctv18/oppo_oplus_realme_sm8850` 精简重构，移除了全部欧加真 / 天玑 / 旧版 6.12.23/38/58 脚本与一加专有补丁，专注于**小米 / REDMI `android16-6.12` GKI 内核**构建（SM8850 等 6.12 GKI 机型通用）。

## 支持的内核版本

| `kernel_target` | 源码来源 | 说明 |
| :--- | :--- | :--- |
| **`6.12.97-aosp`**（默认） | AOSP `android16-6.12-2026-12` | **最新正式季度冻结分支**（`6.12.97`，KMI 稳定，最推荐） |
| **`6.12.92-aosp`** | AOSP `android16-6.12-2026-09` | 2026-09 正式季度分支（`6.12.92`） |
| **`6.12.81-aosp`** | AOSP `android16-6.12-2026-06` | 2026-06 正式季度分支（`6.12.81`，实机已验证稳定） |
| **`6.12-lts-aosp`** | AOSP `android16-6.12-lts` | **滚动最新 LTS 分支**（当前 `6.12.123`，编译时自动识别实际子版本号） |
| **`6.12.69-cctv18`** | `cctv18/android_gki_kernel_common` (`2026-03`) | 保留 `cctv18` 预置补丁与公共 `ccache` 兜底 |

## 支持的 KernelSU 分支与功能开关

- **KernelSU 分支**：`kowsu`（默认，最适配 MidoriSU）、`xxksu`（RexxSU）、`bakasu`（BakaSU）、`ksunext`（KernelSU Next）、`ksu`（官方 KernelSU）、`none`（无内置 KSU，供 LKM 模式使用）。
- **全功能可选开关**：
  - `SUSFS`（默认关闭，按需开启）
  - `KPM`（KPatch-Next 独立实现，默认关闭）
  - `LZ4 1.10.0 + ZSTD 1.5.7`（默认开启）、`LZ4KD`（默认关闭）
  - `TCP 拥塞控制`（`false` / `true` 编入 BBR 但默认保持 `cubic` / `default` 默认 BBR）
  - `网络功能增强`（`ipset` + `IPv6 NAT` + VINTF 配置隐藏补丁）
  - `Droidspaces` 容器支持（`false` / `standard` / `extend`，仅含 GKI 通用补丁）
  - `ADIOS` I/O 调度器（默认关闭以保留小米原厂 `cpq`；AOSP 分支开启时自动应用 `other_patch/adios-6.12.patch`）
  - `Re-Kernel`（AOSP 分支开启时自动拉取 `Sakion-Team/Re-Kernel` 集成）
  - `Baseband-guard` 内核级基带保护（默认开启）

## 云端编译（GitHub Actions）

在仓库的 **Actions → 米系 6.12 GKI 内核构建 (6.12.69 / 6.12.81 / 6.12.97)** 点击 **Run workflow**，选择目标版本与开关即可，编译完成后自动上传工件并发布 Release。

- 辅助工作流：`clean_workflow.yml`（清理历史运行记录）、`cleaner.yml`（清理 `ccache` 缓存）。

## 本地快速编译（WSL2 Ubuntu 24.04 / Linux）

本地脚本会将 Clang 19、Rust 1.82、build-tools、源码归档与 `ccache` 持久化在 WSL2 原生 ext4（`~/.cache/mi-gki-6.12`），二次编译命中缓存约 1.5~3 分钟即可出包，成品输出到仓库 `out/` 目录。

```bash
# 交互式编译
wsl -d Ubuntu-24.04 -- bash /mnt/e/AQYLPZ_WorkMenu/oppo_oplus_realme_sm8850/local/build_mi_6.12_gki.sh

# 非交互一键编译（示例：6.12.81 + KowSU + 默认开关）
wsl -d Ubuntu-24.04 -- bash /mnt/e/AQYLPZ_WorkMenu/oppo_oplus_realme_sm8850/local/build_mi_6.12_gki.sh \
  --target 6.12.81-aosp --ksu kowsu --susfs n --adios n --bbg y --yes
```

## 刷入提醒

- 使用 **MidoriSU**（内置刷写 AnyKernel3）或 **HorizonKernelFlasher** 刷入，刷入前请先备份 `boot` 分区。
- 刷入内置 KSU 的 GKI 内核后，**切勿**再在管理器中点“直接安装（LKM）”覆盖 `init_boot`。

## 鸣谢

- 上游构建框架与工具链：[cctv18/oppo_oplus_realme_sm8850](https://github.com/cctv18/oppo_oplus_realme_sm8850)
- GKI/MidoriSU 参考：[midori01/gki_ksu_workflow](https://github.com/midori01/gki_ksu_workflow)
- 各 KernelSU 分支与补丁作者：KOWX712、RexxSU、Baka-SU、KernelSU-Next、tiann、simonpunk、firelzrd、Sakion-Team、vc-teahouse
