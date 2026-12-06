<h1 align="center">Physically Based Path Tracer</h1>

<p align="center">
  <a href="https://github.com/Nikhil-Doal/ray-tracing/actions/workflows/ci.yml"><img src="https://github.com/Nikhil-Doal/ray-tracing/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/Nikhil-Doal/ray-tracing/actions/workflows/release.yml"><img src="https://github.com/Nikhil-Doal/ray-tracing/actions/workflows/release.yml/badge.svg" alt="Release"></a>
  <a href="https://github.com/Nikhil-Doal/ray-tracing/releases"><img src="https://img.shields.io/github/v/release/Nikhil-Doal/ray-tracing" alt="Latest Release"></a>
  <a href="https://en.cppreference.com/w/cpp/17"><img src="https://img.shields.io/badge/C%2B%2B-17-blue.svg" alt="C++17"></a>
  <a href="https://developer.nvidia.com/cuda-toolkit"><img src="https://img.shields.io/badge/CUDA-12.5-76B900.svg?logo=nvidia&logoColor=white" alt="CUDA"></a>
</p>

<p align="center">
  <a href="assets/renders/san_miguel_4k.png"><img src="assets/renders/san_miguel_4k_preview.jpg" alt="San Miguel, rendered on the GPU at 3840x2160" width="100%"></a>
  <br>
  <sub><b>San Miguel</b>: 9,980,699 triangles at 3840x2160 and 256 samples per pixel, rendered by the CUDA backend on an RTX 3060 in 18.3 minutes (<a href="benchmarks/raw/K1-san-miguel-gpu-3840x2160-spp256.txt">log</a>). Click for the full 4K PNG.</sub>
</p>

<p align="center">
  <img src="assets/renders/san_miguel_4k_crops.jpg" alt="Three 100% crops of the 4K render" width="100%">
  <br>
  <sub>100% crops of the 4K render: wrought-iron chairs, a place setting, a hanging lantern</sub>
</p>

A physically based path tracer written from scratch in C++17, with a multithreaded CPU backend and a CUDA GPU backend. It renders scenes up to ten million triangles with HDR environment lighting and five material types, plus texture, normal and bump maps. Next event estimation with multiple importance sampling handles direct light. Both backends share a binned-SAH BVH builder. Every performance number in this README was measured on one machine, and each has its raw log in [`benchmarks/`](benchmarks/).

<table>
  <tr>
    <td align="center"><b>9,980,699</b><br><sub>triangles in San Miguel,<br>loaded and rendered</sub></td>
    <td align="center"><b>8.6x</b><br><sub>faster GPU render of Sponza<br>after the SAH BVH rewrite</sub></td>
    <td align="center"><b>33.8x</b><br><sub>GPU vs 20-thread CPU<br>on Sponza</sub></td>
    <td align="center"><b>195x</b><br><sub>BVH vs a linear scan<br>of every triangle</sub></td>
    <td align="center"><b>3.2–4.1x</b><br><sub>fewer BVH box tests per ray<br>on Sponza with the SAH</sub></td>
  </tr>
</table>

**Contents:** [Gallery](#gallery) · [How a pixel gets its colour](#how-a-pixel-gets-its-colour) · [Features](#features) · [The BVH](#the-bvh-from-median-split-to-sah) · [CPU and GPU architecture](#cpu-and-gpu-architecture) · [Performance](#performance) · [Build](#build) · [Usage](#usage) · [Project structure](#project-structure) · [Known differences between backends](#known-differences-between-backends) · [Roadmap](#roadmap) · [Credits](#asset-credits)

---

## Gallery

<table>
  <tr>
    <td width="50%"><img src="assets/renders/sponza4k.png" alt="Sponza atrium"><br><sub><b>Sponza</b>: 66,450 triangles, textured Lambertian with bump maps, two directional lights and an HDR sky</sub></td>
    <td width="50%"><img src="assets/renders/bunny_gpu.png" alt="Stanford Bunny"><br><sub><b>Stanford Bunny</b>: 4,970 triangles, GPU, 1080x720 at 1024 spp in 3.56 s (<a href="benchmarks/raw/G1-bunny-gpu-1024spp.txt">log</a>)</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="assets/renders/spheres_fov0.png" alt="Random spheres"><br><sub><b>Random spheres</b>: Lambertian, metal and dielectric spheres under HDR environment light</sub></td>
    <td width="50%"><img src="assets/renders/normal_map.png" alt="Normal and bump mapping"><br><sub><b>Normal and bump maps</b>: back row mapped, front row the same materials without maps</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="assets/renders/spheres_fov1.png" alt="Depth of field"><br><sub><b>Depth of field</b>: thin-lens camera on the CPU backend</sub></td>
    <td width="50%"><img src="assets/renders/san_miguel2k.png" alt="San Miguel 1080p"><br><sub><b>San Miguel</b> at 1920x1080</sub></td>
  </tr>
</table>

---

## How a pixel gets its colour

<p align="center"><img src="benchmarks/figures/light_path_sponza.jpg" alt="One real light path traced through Sponza by the CPU integrator, drawn over a GPU render of the same view" width="100%"></p>
<p align="center"><sub>One real path through Sponza, recorded by <code>benchmark sponza --trace-paths</code> (<a href="benchmarks/raw/L2-sponza-trace-paths-1920x1280.txt">log</a>) and drawn over a 1920x1280, 1024 spp GPU render of the same camera (<a href="benchmarks/raw/L1-sponza-gpu-1920x1280-spp1024.txt">log</a>)</sub></p>

The renderer solves the rendering equation by **Monte Carlo path tracing**. Each sample is a ray that leaves the camera through a random point in the pixel and bounces through the scene. The figure above is one such path, not a sketch. The harness ran the CPU integrator's own steps: `world.hit`, the material's `scatter()`, and the shadow rays of `direct_light`. It logged every ray, and [`make_light_paths.py`](benchmarks/make_light_paths.py) projected them into the camera.

1. **The camera ray lands on the floor under the left arcade.** Both shadow rays are blocked: the sun's by the arch overhead, the fill light's deeper inside the arcade, out of sight behind the pier. No light reaches this point directly, so everything this pixel shows must arrive by bouncing.
2. **The floor scatters the path in a random, cosine-weighted direction.** It crosses the atrium to the right-hand wall, just above the ground-floor arches. The sun is behind this surface, so no shadow ray is traced for it, and the fill light's ray hits the opposite wall.
3. **The next bounce reaches the top of the left wall, in full sun.** This shadow ray is clear, so sunlight enters the path here. The final bounce leaves through the open roof and picks up the HDR sky.

The light collected at 3 flows back along the path to the pixel, multiplied by the surface colour at each bounce. That is why the shaded floor is not black: it is lit by sunlit stone above it. This path ends after three hits, but most paths in Sponza are long. Across the 11,008 paths in the log the mean was 13.1 hits, and 72% were still bouncing at the scene's depth limit of 16. The CPU integrator has no Russian roulette, so a path ends only when it escapes or reaches that limit.

At every hit the integrator collects light in two ways:

1. **Next event estimation (NEE)**, the gold and violet rays. At every non-specular hit, the integrator sends one shadow ray to each explicit light. If nothing blocks it, that light's contribution is added directly. The sun is a delta light: a randomly bounced ray never hits it exactly, so NEE is the only way sunlight enters the image.
2. **BSDF sampling**, the blue rays. The material picks the next direction from its own scattering distribution: cosine-weighted for diffuse, a lobe around the mirror direction for glossy. A bounce ray that escapes adds the HDR sky.

A sphere light can be reached both ways, so the two estimates are combined with **multiple importance sampling** using Veach's power heuristic:

$$w_{\text{bsdf}} = \frac{p_{\text{bsdf}}^2}{p_{\text{bsdf}}^2 + p_{\text{light}}^2}$$

Whichever strategy is better at a given point dominates, and the light is never counted twice. Delta lights (the directional sun, point lights) can only be hit by NEE, so their weight is exactly 1.

### What each bounce adds

Limiting the maximum path depth shows global illumination being built up. At depth 1 only direct sunlight arrives and the shadows are pure black. Depth 2 adds sky light and one bounce off the walls. By depth 4 the image is close to the scene's default of 16.

<p align="center"><img src="assets/renders/sponza_bounce_depth.png" alt="Sponza at max depth 1, 2, 3, 4, 8 and 16" width="100%"></p>
<p align="center"><sub>GPU, 720x480, 256 spp per panel (<a href="benchmarks/raw/">J1 logs</a>)</sub></p>

### Noise and samples

Each pixel is an average of random samples, so its error shrinks as 1/√N: four times the samples halves the noise. Measured against a 16,384-spp reference, the GPU renderer follows this closely: the fitted slope is **N^-0.47** from 16 to 1024 spp.

<p align="center"><img src="assets/renders/sponza_spp_convergence.png" alt="Sponza at 1, 4, 16, 64, 256 and 1024 samples per pixel" width="100%"></p>
<p align="center"><img src="benchmarks/charts/convergence.png" alt="RMSE vs samples per pixel, log-log" width="88%"></p>

### A note on bias

The estimator above is unbiased, but the renderer as a whole is **biased** by design.

- **Clamps:** every NEE contribution and every camera sample is clamped to 15 per channel on both backends. The GPU also clamps path throughput at every bounce. This removes fireflies, rare paths that carry huge energy, at the cost of slightly darkening very bright light paths.
- **Russian roulette** (GPU only) is unbiased on its own. After depth 3 it ends each path with a probability based on its throughput and divides the survivors by their survival probability.
- **Non-finite values:** the CPU zeroes NaN/Inf channels and the GPU drops samples that contain them.

---

## Features

### Rendering

| | |
|---|---|
| Integrator | Monte Carlo path tracing; NEE at every non-specular hit; MIS (power heuristic) for sphere lights |
| Path termination | CPU: recursive to the maximum depth. GPU: iterative, Russian roulette after depth 3 |
| Firefly control | Sample and NEE clamp at 15 on both backends; per-bounce throughput clamp on the GPU |
| Anti-aliasing | A stochastic sub-pixel jitter per sample; the pixel value is the mean |
| Progressive output | `render_cuda` writes the PNG every 8 spp while it renders |
| Tone mapping | Reinhard per channel, then gamma 2 (square root), 8-bit PNG |

### Materials and lights

All five materials work on both backends.

- **Lambertian:** cosine-weighted hemisphere sampling with an analytic PDF, so it takes part in MIS.
- **Metal:** mirror reflection with an optional fuzz that roughens it.
- **Dielectric (glass):** Snell refraction, Schlick Fresnel, total internal reflection. Glass is specular, so it skips NEE: light reaches the scene through glass only by BSDF-sampled paths. The CPU can tint glass.
- **Glossy:** a probabilistic blend of a GGX-style specular lobe (Schlick Fresnel, F0 = 0.04) and a Lambertian base. The PDF accounts for the blend ratio.
- **Emissive:** `DiffuseLight` with a solid colour or a texture. If the emitter is also a registered sphere light, hits on it are MIS-weighted against NEE.

| Light | Sampling | Backends |
|---|---|---|
| Directional | delta: NEE only, MIS weight 1 | CPU, GPU |
| Point | delta: NEE only, MIS weight 1 | CPU only |
| Sphere area light | uniform over the cone it subtends; MIS with BSDF sampling | CPU, GPU |
| HDR environment | equirectangular, bilinear, intensity multiplier; seen by every escaping ray (not importance-sampled) | CPU, GPU |
| Gradient sky | used when no HDR is set | CPU, GPU |

### Textures, normal and bump maps

- **Colour textures** (albedo, emission) are sampled bilinearly and stored as sRGB. The CPU decodes them with the exact sRGB curve, through a 256-entry lookup table. It also builds a mipmap chain at load time, averaged in linear light, and picks a level from the ray distance. The GPU uses a fast x² decode and has no mipmaps.
- **Tangent-space normal maps and grayscale bump maps** work on triangles and spheres, on both backends:
  - The TBN frame comes from UV gradients, orthogonalized with Gram-Schmidt, with a fallback tangent when the UVs are degenerate.
  - Bump maps perturb the shading normal using finite differences of the height texture.
  - The geometric normal is kept for the self-intersection offset, which prevents shadow acne.
- **Map-type detection:** an MTL `map_bump` can be either kind of map, so the OBJ loader checks the image's pixels to tell a normal map from a height map.

### Scenes and assets

- **Wavefront OBJ/MTL** through *tinyobjloader*: triangulation, vertex normals, UVs, `map_Kd`, `Ke`/`map_Ke`, `norm` and `map_bump`. Each MTL entry becomes a Lambertian, metal, dielectric or emissive material, based on `illum`, dissolve and emission.
- **Other primitives:** spheres, planes (infinite, or a finite square) and a rotation wrapper. Planes and rotation are CPU-only.
- **Scene registry:** each scene is one `.cpp` file that fills in a `SceneDesc` and registers itself with `REGISTER_SCENE`. The CPU, CUDA and benchmark programs all list scenes from the same registry.

---

## The BVH: from median split to SAH

Without an acceleration structure, every ray tests every triangle. On the bunny that's **195x slower** than with the BVH, and San Miguel has ten million triangles. A bounding volume hierarchy wraps groups of triangles in boxes: a ray that misses a box skips everything inside it.

How much it skips depends on *where* each node is split. Up to v1.1.0, the builder sorted the primitives along a **random axis** and split them at the count median. The current builder (`objects/bvh.cpp`) uses the **surface area heuristic**. A ray that hits a box hits a child box with probability (child area / parent area), so a split is priced by the expected work it causes:

$$C = C_{\text{trav}} + \frac{A_L N_L + A_R N_R}{A_{\text{parent}}}$$

The cost is counted in units of one primitive test, with $C_{\text{trav}} = 1$.

- **Candidate planes:** primitive centroids are sorted into **16 bins per axis**. The 15 planes between bins are priced in two sweeps per axis.
- **Choice:** the cheapest plane over all three axes wins. A node becomes a leaf when splitting would cost more than testing its primitives directly; a leaf holds at most 4.
- **Fallback:** when no SAH split exists (all centroids coincide) or the tree reaches depth 40, the builder splits at the median of the widest axis, which bounds the depth.
- **Determinism:** the same input always produces the same tree.

These are the two real trees over Sponza (one v1.1.0 build), dumped by the benchmark harness, with every node at depth 11 drawn:

<p align="center"><img src="benchmarks/figures/bvh_boxes_sponza.png" alt="Node boxes at depth 11 of the v1.1.0 BVH and the SAH BVH over Sponza" width="100%"></p>

The median split cuts straight through geometry, so its boxes stretch across the atrium and overlap. Their summed area is **21x** the root's. The SAH wraps its boxes around the columns and arches, for **3.7x**. Summed box area is a proxy for the number of boxes a random ray must test.

### Measured: work per ray

`benchmark <scene> --heatmap DIR` shoots one primary ray through every pixel centre. It counts the box and triangle tests the real traversal performs, step for step, in both versions:

<p align="center"><img src="benchmarks/figures/bvh_heatmap_sponza.png" alt="Heatmap of box tests per primary ray on Sponza, v1.1.0 vs SAH" width="100%"></p>
<p align="center"><img src="benchmarks/charts/bvh_work_per_ray.png" alt="Box and triangle tests per primary ray, v1.1.0 vs SAH" width="88%"></p>

The same harness and settings were used for both. Both trees find exactly the same hits: 751,921 of 777,600 rays on Sponza. Because v1.1.0 splits on a random axis, its tree changes between builds. Three builds of Sponza averaged 217–274 box tests per ray, **3.2–4.1x** more than the SAH's 67.6, and 4.0–6.1x more triangle tests.

On San Miguel, the most expensive pixels for the SAH tree are the tree foliage and the fine detail of the wrought-iron chairs and table settings:

<p align="center"><img src="benchmarks/figures/bvh_heatmap_san_miguel.png" alt="Heatmap of box tests per primary ray on San Miguel" width="80%"></p>

### Layout and traversal

- **Flat layout:** nodes are flattened depth-first into 56-byte `BVHFlatNode`s. An internal node's first child is always the next node, so only the second child's index is stored.
- **CPU traversal:** iterative with a 64-entry stack. It visits the child on the ray's side of the split first and computes one reciprocal per ray instead of three divisions per box. Boxes are tested against the closest hit so far, so boxes behind a found hit are skipped without being opened.
- **One builder for both backends:** the BVH is always built **on the CPU**.
  - The GPU path runs the same builder over its float copies of the primitives, reorders them into leaf order, rounds the node boxes outward to float and pads zero-thickness boxes, then uploads everything.
  - GPU traversal uses a 128-entry stack and visits the nearer child first, by box entry distance.

---

## CPU and GPU architecture

```mermaid
flowchart LR
    S["Scene .cpp<br/>REGISTER_SCENE"] --> D["SceneDesc<br/>geometry, camera, lights, sky"]
    D --> B1["SAH BVH build<br/>CPU, double"]
    B1 --> C1["render_image<br/>64x64 tiles, atomic counter,<br/>hardware_concurrency threads"]
    D --> F["build_flat_scene<br/>tagged unions, flat arrays"]
    F --> B2["same SAH builder<br/>float boxes, leaf order"]
    B2 --> U["upload<br/>cudaMemcpy"]
    U --> K["render_kernel<br/>16x16 blocks, 4 spp per launch"]
    K --> N["normalize_kernel<br/>+ readback"]
    C1 --> P["save_png<br/>Reinhard, gamma 2"]
    N --> P
```

**CPU backend (`render`).**
- **Arithmetic:** double precision, with virtual dispatch over `Hittable`, `Material` and `Texture`, and `std::shared_ptr` ownership.
- **Threading:** the image is cut into 64x64 tiles, and `std::thread::hardware_concurrency()` workers take tiles from an atomic counter. One thread renders all samples of a tile.
- **Random numbers:** each thread has its own `mt19937`, seeded from `std::random_device`, so repeated renders differ by sampling noise.

**GPU backend (`render_cuda`).**
- **Data layout:** at upload, all CPU-side polymorphism is resolved into tagged unions and enums. Primitives, materials, textures and BVH nodes go into contiguous device arrays addressed by integer indices, not pointers.
- **Kernels:** one thread per pixel in 16x16 blocks, single precision with `--use_fast_math`. `render_kernel` runs in batches of 4 spp, accumulating into a device buffer that lives across batches, which lets `render_cuda` save progressive PNGs between launches.
- **Random numbers:** cuRAND state per pixel, with a fixed seed (`1337 + pixel`). The same scene always produces the same image.
- **Where the time goes:** Nsight Systems shows the render kernel takes **99.7%** of the end-to-end time on Sponza at its full settings. Uploading all of San Miguel (ten million triangles plus textures) takes about 0.29 s; one 4-spp kernel launch on it at 1920x1080 takes 4.5 s.

The two integrators are separate implementations, so their features differ; see the [differences table](#known-differences-between-backends). The camera is one visible example: the CPU renders thin-lens depth of field, while the GPU ignores the aperture.

<p align="center"><img src="assets/renders/random_spheres_cpu_vs_gpu.png" alt="random_spheres on CPU (depth of field) and GPU (pinhole)" width="100%"></p>
<p align="center"><sub><code>random_spheres</code> (aperture 1.0), 800x400, 256 spp: CPU 7.39 s, GPU 0.36 s (<a href="benchmarks/raw/G3-spheres-cpu-vs-gpu-800x400-spp256.txt">log</a>)</sub></p>

---

## Performance

All numbers come from [`src/benchmark/test.cu`](src/benchmark/test.cu), on one machine ([details](benchmarks/machine.md)):

- **CPU:** Intel Core i7-12700 (12 cores, 20 threads), 16 GB DDR4-3200.
- **GPU:** NVIDIA RTX 3060 12 GB, driver 610.60, CUDA 13.2 built with `-arch=native`.
- **Build and OS:** Windows 11, MSVC 19.50, Release build, "Best performance" power mode, on AC.

Every command, its full output and the min–max ranges are in [`benchmarks/results-2026-12-05.md`](benchmarks/results-2026-12-05.md) and [`benchmarks/raw/`](benchmarks/raw/). The charts are generated from those logs by [`make_charts.py`](benchmarks/make_charts.py).

<details>
<summary><b>Methodology: what exactly is timed</b></summary>

- Each path gets **one untimed warm-up run**, then 3 or 5 timed runs. The tables show the **median**.
- **BVH build** is timed separately from rendering. For the CPU paths it is `build_bvh()`. For the GPU it is `build_flat_scene()`, the CPU-side flatten plus BVH build.
- **Render** on the CPU is `render_image()` (all threads) or `render_rows()` (one thread). On the GPU it is the whole `cuda_render()` call, **end to end**: upload, RNG init, every kernel batch, readback and frees.
- The CUDA context is created with `cudaFree(0)` before anything is timed.
- Throughput is width × height × spp ÷ median render time.
- The v1.1.0 numbers come from that tag, built in its own worktree and run with the same harness at identical settings, interleaved with the new runs.

```bash
./benchmark <scene> [--spp N] [--size WxH] [--depth N] [--runs N] [--warmup 0|1]
            [--paths cpu1,cpumt,gpu,raw] [--baseline P] [--save-dir DIR]
            [--heatmap DIR] [--trace-paths DIR]
```

| Path | What it runs |
|---|---|
| `raw` | no BVH, one thread: a linear scan of every primitive (only when listed) |
| `cpu1` | SAH BVH, one thread |
| `cpumt` | SAH BVH, tiles across all hardware threads (default) |
| `gpu` | flatten + BVH build on the CPU, then `cuda_render` (default) |

</details>

### SAH BVH vs the v1.1.0 BVH

<p align="center"><img src="benchmarks/charts/sah_vs_old_bvh.png" alt="Render time, v1.1.0 BVH vs SAH BVH" width="88%"></p>

| Scene | Path | Settings | BVH build old → new | Render old | Render new | Speedup |
|---|---|---|---:|---:|---:|---:|
| Sponza | CPU, 20 threads | 720x480, 16 spp, 3 runs | 0.615 → 0.172 s | 77.0 s | 20.0 s | **3.84x** |
| Sponza | GPU, end to end | 1080x720, 200 spp, 3 runs | 0.089 → 0.203 s | 137.5 s | 16.0 s | **8.61x** |
| Stanford Bunny | CPU, 20 threads | 1080x720, 32 spp, 5 runs | 0.034 → 0.018 s | 3.465 s | 2.064 s | **1.68x** |
| Stanford Bunny | GPU, end to end | 1080x720, 32 spp, 5 runs | 0.005 → 0.015 s | 0.223 s | 0.118 s | **1.89x** |

The larger the scene, the more tree quality matters, so Sponza gains far more than the bunny. The SAH build is also faster than the old CPU builder, which fully sorted the primitives at every node. On the GPU path, flatten plus SAH build takes longer than the old median-split builder did, but that costs about 0.1 s against a 121 s saving.

### GPU vs CPU

<p align="center"><img src="benchmarks/charts/gpu_vs_cpu.png" alt="Render time, CPU vs GPU" width="88%"></p>

| Scene | Settings | CPU (20 threads) | GPU (end to end) | CPU Msamples/s | GPU Msamples/s | Speedup |
|---|---|---:|---:|---:|---:|---:|
| Sponza | 720x480, 64 spp, 5 runs | 78.8 s | 2.330 s | 0.28 | 9.5 | **33.8x** |
| Stanford Bunny | 1080x720, 100 spp, 5 runs | 6.478 s | 0.358 s | 12.0 | 217.2 | **18.1x** |

At Sponza's own settings (1080x720, 200 spp, depth 16) the GPU takes **16.0 s** end to end. The Sponza CPU runs use a smaller image to keep each measurement short.

**San Miguel** (9,980,699 triangles, depth 20, one run each):

| Path | Settings | BVH build (CPU) | Render | Msamples/s |
|---|---|---:|---:|---:|
| GPU | 960x540, 8 spp | 35.6 s (flatten + build) | 2.70 s | 1.53 |
| GPU, the 4K image above (no warm-up) | 3840x2160, 256 spp | 35.0 s (flatten + build) | 1,099 s | 1.93 |
| CPU, 20 threads | 480x270, 2 spp | 33.5 s | 3.99 s | 0.065 |

Building the BVH over ten million triangles takes about 35 s on one CPU thread. At small sizes that is longer than the render itself.

### Multithreading

<p align="center"><img src="benchmarks/charts/thread_scaling.png" alt="Render time, 1 thread vs 20 threads" width="88%"></p>

| Scene | Settings | 1 thread | 20 threads | Speedup |
|---|---|---:|---:|---:|
| Stanford Bunny | 360x240, 8 spp (24 tiles), 5 runs | 0.398 s | 0.076 s | 5.25x |
| Stanford Bunny | 720x480, 8 spp (96 tiles), 5 runs | 1.521 s | 0.183 s | 8.33x |
| Sponza | 720x480, 4 spp (96 tiles), 3 runs | 39.1 s | 4.559 s | 8.58x |

At 360x240 there are only 24 tiles, too few to keep 20 threads busy. The i7-12700 has 8 performance cores with Hyper-Threading and 4 efficiency cores, so 20x is not the ceiling to expect.

### Do the CPU and GPU agree?

Each scene was rendered at 360x240, 256 spp on both backends. A second CPU render (different random seed) gives the noise floor. The differences, measured with [`compare_images.py`](benchmarks/compare_images.py), are in 8-bit levels out of 255:

| Scene | GPU vs CPU: mean abs / RMSE / bias | CPU vs CPU (noise): mean abs / RMSE / bias |
|---|---|---|
| Stanford Bunny | 0.98 / 1.98 / +0.01 | 0.98 / 1.97 / −0.01 |
| Sponza | 5.70 / 7.39 / **+4.24** | 4.05 / 5.86 / +0.01 |

On the untextured bunny the backends differ only by noise. On Sponza the GPU is consistently about 4 levels brighter. Several known differences could explain it, and none was isolated:

- the GPU's x² sRGB decode is brighter in the mid-tones (0.252 vs 0.216 for byte 128);
- the GPU has no mipmaps;
- the GPU uses Russian roulette and a per-bounce clamp;
- the GPU runs in float with fast math, the CPU in double.

<p align="center"><img src="benchmarks/images/sponza_cpu_vs_gpu.png" alt="Sponza CPU, GPU and difference" width="100%"></p>
<p align="center"><sub>Sponza, 360x240, 256 spp: CPU | GPU | absolute difference × 4</sub></p>

---

## Build

**Requirements**

- CMake 3.18+ (3.24+ for `-DCMAKE_CUDA_ARCHITECTURES=native`) and a C++17 compiler (MSVC, GCC or Clang).
- CUDA Toolkit with cuRAND, optional: it is needed for `render_cuda` and `benchmark`.
- Nothing else: stb_image, stb_image_write and tinyobjloader are vendored.

**Windows** (Visual Studio 2026, the configuration used for every measurement above):

```powershell
cmake -S . -B build -G "Visual Studio 18 2026" -A x64 -DCMAKE_CUDA_ARCHITECTURES=native
cmake --build build --config Release -j
ctest --test-dir build -C Release --output-on-failure
cd build\Release
```

**Linux** (Ninja or Make), as in CI:

```bash
cmake -S . -B build/release -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_CUDA_ARCHITECTURES=native
cmake --build build/release -j
ctest --test-dir build/release --output-on-failure
cd build/release
```

> **Run from two folders down.** Scenes load assets from `../../assets/...`, so run the executables from a folder exactly two levels below the repository root: `build/Release` with Visual Studio, or `build/release` with single-config generators.

If `CMAKE_CUDA_ARCHITECTURES` is not set, it defaults to 86 (Ampere). Without a CUDA compiler, only the CPU targets (`render` and the tests) are built.

---

## Usage

```bash
# CPU renderer: the flags override the scene's own settings
./render <scene> <output.png> [--spp N] [--size WxH] [--depth N]

# GPU renderer: uses the scene's settings, saves a progressive PNG every 8 spp
./render_cuda <scene> <output.png>
```

Scenes: `random_spheres` (the default), `test` (Stanford Bunny), `sponza`, `normal_map_test` and `san_miguel`. San Miguel's assets are not in the repository; see the [credits](#asset-credits). `render` prints its render time.

```bash
./render                                                              # random_spheres -> ../../image.png
./render sponza ../../sponza_preview.png --size 480x320 --spp 16      # quick CPU preview, 7.2 s here
./render_cuda sponza ../../sponza.png                                 # GPU, full settings: 1080x720, 200 spp
./render_cuda san_miguel ../../san_miguel.png                         # GPU, ~10M triangles
./benchmark san_miguel --size 3840x2160 --spp 256 --runs 1 --warmup 0 --paths gpu --save-dir ../../out
                                                                      # GPU at any size/spp (render_cuda has no flags)
./benchmark sponza --heatmap ../../heat                               # BVH cost per pixel (PFM)
./benchmark sponza --size 1920x1280 --trace-paths ../../paths         # log real light paths (CSV)
```

Per-scene parameters live in `SceneDesc`. `render` can override the first four from the command line:

| Parameter | Default | Description |
|---|---|---|
| `width`, `height` | 1080, 720 | image size (`--size WxH`) |
| `samples_per_pixel` | 200 | samples per pixel (`--spp`) |
| `max_depth` | 60 | maximum bounce depth (`--depth`) |
| `vfov` | 60.0 | vertical field of view, in degrees |
| `aperture` | 0.0 | lens aperture for depth of field (CPU only) |
| `focus_dist` | auto | focus distance; negative means the distance from `lookfrom` to `lookat` |
| `sky_hdr_path` | (empty) | HDR environment map |
| `sky_intensity` | 1.0 | sky radiance multiplier |

---

## Project structure

```bash
├── core/              # Vec3, Ray, Camera, Hittable interface
├── objects/           # Sphere, Triangle, Plane, Rotate, SAH BVH (bvh.cpp), OBJ loader
├── materials/         # Lambertian, Metal, Dielectric, Glossy, Emissive
├── textures/          # image textures (sRGB LUT, mipmaps), HDR textures, solid colours
├── lights/            # directional, point and sphere area lights
├── renderer/
│   ├── renderer.h     # CPU integrator (ray_color, NEE, MIS, tiling)
│   └── cuda/          # GPU scene layout, BVH upload, kernels
├── scenes/            # scene definitions and the registry
├── utils/             # PNG writer (tone mapping), sampling helpers
├── external/          # vendored stb_image, stb_image_write, tinyobjloader
├── src/               # main.cpp (CPU), main_cuda.cu (GPU), benchmark/test.cu
├── tests/             # regression tests, BVH vs brute force
├── benchmarks/        # machine, results, raw logs, charts, figures and the scripts that draw them
└── assets/            # models, textures, HDR maps, renders
```

<details>
<summary><b>Adding a new scene</b></summary>

Create `scenes/scene_foo.cpp`, fill in a `SceneDesc` and register it:

```cpp
#include "scene_registry.h"

static SceneDesc build_foo() {
    SceneDesc desc;
    // ... geometry, camera, lights ...
    return desc;
}

REGISTER_SCENE("foo", build_foo);
```

Add the file to the `rt_scenes` library in `CMakeLists.txt`. That library is an OBJECT library on purpose, so the linker can't drop the self-registering scene. The CPU, CUDA and benchmark programs then find the scene automatically.

</details>

---

## Known differences between backends

| | CPU (`render`) | GPU (`render_cuda`) |
|---|---|---|
| Precision | double | float, `--use_fast_math` |
| Integrator | recursive to max depth | iterative, Russian roulette after depth 3, per-bounce throughput clamp |
| Non-finite samples | channel zeroed | sample dropped |
| Point lights | yes | no |
| Planes, `Rotate` | yes | skipped / rotation ignored |
| Depth of field | thin lens | pinhole (aperture ignored) |
| Texture decode | exact sRGB, mipmaps | x² approximation, no mipmaps |
| Dielectric tint | yes | no |
| RNG | `mt19937` per thread, random seed | cuRAND per pixel, fixed seed |
| Command-line overrides | `--spp`, `--size`, `--depth` | none (use `benchmark --save-dir`) |

---

## Roadmap

- **GPU kernel optimisation.** The render kernel takes 99.7% of the end-to-end GPU time on Sponza.
- **One integrator for the CPU and the GPU.** This would remove every row of the table above.
- **A parallel BVH build.** The builder is single-threaded: 35 s for San Miguel's ten million triangles.
- **Environment importance sampling.** A CDF over the HDR map, so bright sky regions are sampled directly.
- **Denoising.** Intel Open Image Denoise or the OptiX denoiser.
- **Hardware ray tracing.** OptiX or Vulkan ray tracing on RT cores, replacing the software BVH traversal.
- **More rendering features:**
  - bidirectional path tracing or Metropolis light transport;
  - a Disney principled BSDF;
  - volumetric scattering;
  - motion blur;
  - spectral rendering.
- **Interactive preview** with progressive refinement.

---

## References

- Shirley, P. (2020). *Ray Tracing in One Weekend*. https://raytracing.github.io/
- Pharr, M., Jakob, W., & Humphreys, G. (2016). *Physically Based Rendering: From Theory to Implementation* (3rd ed.). Morgan Kaufmann.
- Veach, E. (1997). *Robust Monte Carlo Methods for Light Transport Simulation*. PhD thesis, Stanford University.

---

## Asset credits

Models were downloaded from Morgan McGuire's Computer Graphics Archive: https://casual-effects.com/data

- **Sponza:** modelled by Marko Dabrovic; UVs and crack errors fixed by Kenzie Lamar at Vicarious Visions; bump maps by Morgan McGuire ([copyright.txt](assets/models/sponza/copyright.txt)).
- **San Miguel:** too large for GitHub, so it is gitignored. Place it in `assets/models/San_Miguel/`.
- **Vendored libraries:**
  - [stb_image](external/stbimagewrite/stb_image.h) v2.30 and [stb_image_write](external/stbimagewrite/stb_image_write.h) v1.16 by Sean Barrett (public domain / MIT);
  - [tinyobjloader](external/tinyobjloader/tiny_obj_loader.h) (MIT, Syoyo Fujita and contributors).
