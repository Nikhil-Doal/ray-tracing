# Benchmark machine

Recorded 2026-12-05 with the commands listed under each section.

## CPU and memory

| | |
|---|---|
| CPU | 12th Gen Intel Core i7-12700 |
| Cores / threads | 12 cores (8 P + 4 E), 20 logical processors |
| `std::thread::hardware_concurrency()` | 20 (printed by `benchmark`) |
| RAM | 16 GB (2 x 8 GB DDR4-3200), 15.7 GB visible to Windows |
| System | Lenovo 90T00003US (desktop) |

Source: `Get-CimInstance Win32_Processor`, `Win32_ComputerSystem`, `Win32_PhysicalMemory`.
The P/E split is not reported by WMI; it is the published configuration of the i7-12700.

## GPU

| | |
|---|---|
| GPU | NVIDIA GeForce RTX 3060, 12288 MiB, compute capability 8.6, 28 SMs |
| Driver | 610.60 (WDDM), CUDA UMD version 13.3 |
| Power limit | 170 W |
| nvcc | CUDA compilation tools 13.2, V13.2.51 |
| CUDA runtime used by `benchmark` | 13.2 (driver API 13.3) |
| Build flags | `-DCMAKE_CUDA_ARCHITECTURES=native` (sm_86), `--use_fast_math` (set in CMakeLists.txt) |

Source: `nvidia-smi`, `nvidia-smi --query-gpu=...`, `nvcc --version`, and the `benchmark` header
(`cudaGetDeviceProperties`, `cudaRuntimeGetVersion`, `cudaDriverGetVersion`).

The same GPU also drives the desktop display (`Disp.A On` in `nvidia-smi`).

## Toolchain and OS

| | |
|---|---|
| OS | Windows 11 Home, version 10.0.26300 (build 26300) |
| Compiler | MSVC 19.50.35721.0 (Visual Studio 18 2026 generator) |
| CMake | 4.2.3 |
| Build type | Release (multi-config generator, `--config Release`) |

Source: `Win32_OperatingSystem`, `build/CMakeFiles/4.2.3/CMakeCXXCompiler.cmake`, `cmake --version`.

## Power

| | |
|---|---|
| Power source | AC (desktop; `Win32_Battery` reports no battery) |
| Power plan | "Lenovo Default" (`powercfg /getactivescheme`) |
| Windows power mode | "Best performance" for all timed runs |

The power mode was "Balanced" at the start of the session (empty `ActiveOverlayAcPowerScheme`
under `HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes`). It was switched before
any measurement with `powercfg /overlaysetactive ded574b5-45a0-4f42-8737-46345c09c238`, and the
registry value then read back as that GUID (Best performance).

Background apps were not closed: Chrome, Edge and VS Code were open and listed as GPU clients by
`nvidia-smi`, and the RTX 3060 also drives the display.
