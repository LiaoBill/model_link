# Model Scripts

跨平台脚本，用于管理 AI 模型文件，解决大模型文件在多个项目间占用大量磁盘空间的问题。

> :gb: This document is also available in [English](README.md)。

## 要解决的问题

AI 项目往往需要下载几十 GB 的模型文件。如果每个项目都独立拷贝一份，会严重浪费磁盘空间。更好的做法是：

- 模型**只下载一次**到共享的缓存目录
- 项目目录通过硬链接指向缓存中的文件
- 硬链接：不同路径指向磁盘上**同一个物理文件**，不占额外空间

## 适用场景

ModelScope 和 HuggingFace 本身已经具备本地缓存机制，模型只需下载一次，不会重复存储。本方案基于该缓存层之上，适用于以下场景：

- 通过 `cache_dir` 参数或 `HF_HOME` / `MODELSCOPE_CACHE` 环境变量指定了自定义缓存目录
- 设置了 `HF_HUB_OFFLINE=1` 强制离线模式，完全依赖本地缓存的模型

**本脚本解决的问题：** 即使有原生缓存，每个项目仍需通过某种方式引用模型文件。直接拷贝会浪费磁盘空间。这些脚本会在共享缓存与项目的 `ckpts/` 目录之间创建**硬链接** — 同一物理文件，零额外磁盘占用，且兼容所有从本地目录读取模型的加载代码。

## 支持的平台

| 平台 | 文件身份标识 | 硬链接命令 |
|------|------------|-----------|
| Windows (NTFS) | NTFS File ID (`fsutil`) | `mklink /H` |
| macOS (APFS/HFS+) | inode (`stat`) | `ln` |
| Linux (ext4/xfs/...) | inode (`stat`) | `ln` |

## 脚本说明

| 脚本 | Windows | macOS/Linux | 作用 |
|------|---------|-------------|------|
| `download_models` | `.ps1` | `.sh` | 下载模型到缓存目录 → 在 `ckpts/` 下创建硬链接 |
| `verify_links` | `.ps1` | `.sh` | 检查 `ckpts/` 下的文件是硬链接还是独立副本 |

## 工作流程

```
┌──────────────────────────────────────────────────┐
│  download_models                                 │
│                                                  │
│  ① 下载模型到共享缓存                              │
│     modelscope  → $MODELSCOPE_CACHE (或 ~/.cache/modelscope)
│     huggingface → $HF_HOME (或 ~/.cache/huggingface)       │
│                                                  │
│  ② 在目标目录下创建硬链接                           │
│     ckpts/<model>/file.safetensors               │
│          ↕ (同一个物理文件 / inode 相同)            │
│     ~/.cache/modelscope/models/<org>/<model>/... │
└──────────────────────────────────────────────────┘
                            │
                            ▼
┌──────────────────────────────────────────────────┐
│  verify_links                                    │
│                                                  │
│  检查每个文件的身份标识是否与缓存中的一致            │
│  [OK]  = 硬链接，不占额外空间                      │
│  [COP] = 独立副本，浪费空间，需修复                  │
└──────────────────────────────────────────────────┘
```

---

## 使用方法：Windows (PowerShell)

### 1. 下载模型并创建硬链接

```powershell
# 默认读取同目录下的 models_to_download.txt
.\model_scripts\download_models.ps1

# 或指定自定义选项
.\model_scripts\download_models.ps1 -InputFile .\model_scripts\models_to_download.txt
.\model_scripts\download_models.ps1 -ProjectRoot E:\my_project
```

### 2. 验证链接状态

```powershell
.\model_scripts\verify_links.ps1 -TargetDir .\ckpts
```

---

## 使用方法：macOS / Linux (Bash)

### 1. 下载模型并创建硬链接

```bash
# 先赋予执行权限
chmod +x model_scripts/download_models.sh model_scripts/verify_links.sh

# 默认读取同目录下的 models_to_download.txt
./model_scripts/download_models.sh

# 或指定自定义选项
./model_scripts/download_models.sh --input-file ./model_scripts/models_to_download.txt
./model_scripts/download_models.sh --project-root /home/user/my_project
```

### 2. 验证链接状态

```bash
./model_scripts/verify_links.sh --target-dir ./ckpts
# 或简写为：
./model_scripts/verify_links.sh ./ckpts
```

---

## 行为说明（全平台一致）

- 如果共享缓存中已有该模型 → 跳过下载，直接创建硬链接
- 如果目标目录下已有硬链接（身份标识一致）→ 跳过，无需重复创建
- 如果目标目录下是独立副本 → 删除并替换为硬链接
- 可重复安全运行，不会重复下载

## 下载清单格式

`models_to_download.txt` 每行一个模型：

```txt
# modelscope 模型
modelscope download <org>/<model> --local_dir ckpts/<dirname>

# huggingface 模型
huggingface-cli download <org>/<model> --local_dir ckpts/<dirname>
```

## 前置条件

**所有平台：**
- 已安装 `modelscope` 和 `huggingface-cli` 命令行工具

**Windows：**
- NTFS 文件系统
- PowerShell 5.1+ 或 PowerShell Core

**macOS / Linux：**
- Bash 4.0+（需要 `mapfile`）

## 自定义缓存路径

默认缓存路径：

| 平台 | 路径 |
|------|------|
| modelscope | `$MODELSCOPE_CACHE`，未设置则为 `~/.cache/modelscope` |
| huggingface | `$HF_HOME`，未设置则为 `~/.cache/huggingface` |

通过环境变量自定义：

**Windows (PowerShell)：**
```powershell
$env:MODELSCOPE_CACHE = "E:\vault\models\modelscope"
$env:HF_HOME = "E:\vault\models\huggingface"
.\model_scripts\download_models.ps1
```

**macOS / Linux (Bash)：**
```bash
export MODELSCOPE_CACHE="/data/models/modelscope"
export HF_HOME="/data/models/huggingface"
./model_scripts/download_models.sh
```

## 添加更多模型

在 `models_to_download.txt` 中追加新行即可。所有脚本均由该文件驱动，不绑定任何特定模型。

## 输出示例（verify_links）

```
========================================
  Model: some-model
----------------------------------------
  [OK]  model-00001-of-00005.safetensors
  [OK]  model-00002-of-00005.safetensors
  ...
  linked: 15 | copies: 0 | missing: 0

========================================
  SUMMARY:
    Linked to cache: 51
```

如果看到 `[COP]`，说明存在独立副本浪费空间，重新运行 `download_models` 即可修复。
