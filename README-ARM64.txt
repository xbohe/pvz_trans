pvz_trans 杂交版 —— 飞腾 D3000 / 麒麟 V10 ARM64 方案
==========================================================

先分清两件事
------------
1. 这个仓库是《植物大战僵尸杂交版 0.34》的 Godot 移植，
   和之前我们处理的 pvz_perf（原版性能优化版）不是同一个游戏，
   资源不通用。你手上的 main.pak64 在这里用不上。

2. 上游只发布：macOS Universal / Linux x86_64 / iPhone / Windows / Android。
   没有任何 arm64 Linux 包，也没有相关 issue。


结论：arm64 能做，但不是 fork 后直接跑现成 Actions
--------------------------------------------------
上游仓库 .github/workflows 目录不存在（API 返回 404），没有任何现成 workflow；
linux/build_linux.sh 硬编码 x86_64，且依赖一份不随仓库发布的私有 Godot
重建工程 PVZ_REBUILD，这四个条件决定 fork 后照原样跑必然失败。

但技术上 arm64 完全可行，理由有三：
  - Godot 4.7.2 官方提供 Godot_v4.7.2-stable_mono_linux_arm64.zip
    和含 templates/linux_release.arm64 的 mono 导出模板
  - 杂交版原版程序集 machine=0xaa64（原生 ARM64）、纯 IL、0 个 P/Invoke，
    天然适配 arm64（作者迁移笔记第 1 节实测）
  - pck 未加密、无原生插件，跨平台通用

所以本方案绕开私有重建工程，用公开原料"换运行时"组装 arm64：
  上游 Linux x86_64 包 -> 原版 pck + 纯 IL 程序集 + 依赖 DLL
  Godot 4.7.2 mono 模板 -> linux_release.arm64 引擎
  NuGet .NET 9.0.17 linux-arm64 runtime/host pack -> arm64 原生库


文件说明
--------
build_arm64.sh   组装脚本（放到 fork 仓库的 linux/build_arm64.sh）
build-arm64.yml  GitHub Actions workflow（放到 .github/workflows/build-arm64.yml）


用法 A：fork + Actions（推荐）
-----------------------------
1. fork https://github.com/liiilhhh02/pvz_trans
2. 把 build_arm64.sh 放到 linux/build_arm64.sh
3. 把 build-arm64.yml 放到 .github/workflows/build-arm64.yml
4. Actions -> Build PvZ Hybrid Linux ARM64 -> Run workflow
   参数保持默认（v0.34 / 4.7.2-stable / 9.0.17）
5. 跑完从 Artifacts 下载 PvzHybrid-linux-arm64-v0.34


用法 B：本地跑（任意架构的 Linux/macOS/WSL 均可）
-------------------------------------------------
  bash build_arm64.sh
产物同目录 build/PvzHybrid-linux-arm64-v0.34.tar.gz
已下载过的原料会缓存在 .arm64-work/，失败重跑不重复下载。


Assembly 流程
-------------
1. 下载 v0.34 Linux x86_64 包（若 X64_ZIP 指定本地文件则跳过下载）
2. 从包里取 PvzHybrid.pck 和 data_*_x86_64 目录
3. 下载 Godot mono 模板 tpz（约 1.2GB），只提取 linux_release.arm64
4. 从 NuGet 下载 .NET 9.0.17 linux-arm64 runtime + host pack
5. 组装 data_PlantsVsZombies_linuxbsd_arm64/：
   - 游戏依赖 DLL 沿用上游（纯 IL，跨平台）
   - 框架 DLL 用 arm64 runtime pack 版本覆盖
   - 原生 .so 全部换成 arm64
   - deps.json 的 RID 从 linux-x64 改成 linux-arm64
6. 校验：程序集 md5 与原版一致、所有 ELF 都是 aarch64
7. 打包 tar.gz 并输出 SHA256


已知风险（如实说明）
-------------------
1. 未实机验证：上游 x86_64 包本身也没在 Linux 上启动测试过（作者原话），
   本 arm64 包更是只做了静态校验。飞腾 D3000 上可能需要现场调。

2. glibc：上游 Linux 包要求 glibc >= 2.31，麒麟 V10 是 2.28。
   Godot 4.7 模板可能也高于 2.28。若报 GLIBC 版本错误：
   - 首选：复用之前做的"应用目录内 glibc 2.38 loader + --library-path"方案
     （pvz-perf-kylin-v10-glibc-patch.zip 那套），不改系统
   - 或：找 glibc 2.28 基线构建的 Godot arm64 模板

3. 图形后端：Godot 4.x 需要 Vulkan 1.0 或 OpenGL ES 3.0。
   飞腾 D3000 通常配国产 GPU 或 AMD，需先确认驱动：
      lspci | grep -iE 'vga|3d|display'
      glxinfo -B
      vulkaninfo --summary
   若都没有可用后端，和之前 Caicos 显卡一样会卡在图形层。
   这种情况下退回网页版 pvz_perf（WebGL 2）更省事。

4. .NET 版本必须精确匹配游戏的 includedFrameworks（当前 9.0.17），
   否则 hostfxr 报 0x80008096 框架找不到。

5. 模组编辑器（游戏内 Roslyn 编译 C#）在 arm64 上未验证，
   主流程不受影响。


出处
----
上游仓库：https://github.com/liiilhhh02/pvz_trans
Godot 4.7.2 发布页：https://github.com/godotengine/godot/releases/tag/4.7.2-stable
迁移笔记：mac/MIGRATION_NOTES.md（架构核对、machine 补丁、数据目录配方）
GitHub arm64 runner：ubuntu-24.04-arm（公开仓库免费）
