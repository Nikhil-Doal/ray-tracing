// src/benchmark/test.cu
//
// Times the render paths on one scene at identical settings:
//   raw   - HittableList linear scan (no BVH), 1 thread         (only when asked for)
//   cpu1  - CPU BVH, 1 thread
//   cpumt - CPU BVH, all hardware threads, tile work-stealing
//   gpu   - CUDA path: CPU-side flatten + BVH build, then cuda_render (upload, kernels, readback)
//
// Every path gets one untimed warm-up run (--warmup 0 skips it), then --runs timed runs; the
// summary reports the median and the min-max range. Setup (BVH build / flatten) and render are
// timed separately.
//
// --heatmap DIR renders nothing: it shoots one primary ray through each pixel centre, counts the
// BVH box tests and primitive tests the traversal makes, and writes both counts as PFM images.
// The same file builds against the SAH BVH (objects/bvh.h) and the v1.1.0 BVHNode, so the two
// trees can be compared ray for ray.
//
// --trace-paths DIR renders nothing either: it follows the CPU integrator's paths from a grid of
// pixels and writes every hit, shadow ray and escape (with what the camera can see of each) to CSV.
//
// Usage (run from a folder two levels below the repo root, e.g. build/Release/):
//   benchmark <scene> [--spp N] [--size WxH] [--depth N] [--runs N] [--warmup 0|1]
//             [--paths cpu1,cpumt,gpu,raw] [--baseline PATH] [--save-dir DIR] [--verbose]
//             [--heatmap DIR] [--trace-paths DIR]
//   benchmark sponza --size 720x480 --spp 16 --paths cpumt,gpu

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#else
#include <fcntl.h>
#include <unistd.h>
#endif

#include <cuda_runtime.h>

#include "../../core/vec3.h"
#include "../../core/camera.h"
#include "../../objects/hittable_list.h"
// v1.1.0 has objects/bvh_node.h (median-split BVHNode); later versions have the SAH BVH.
#if __has_include("../../objects/bvh.h")
#include "../../objects/bvh.h"
#define RT_SAH_BVH 1
#else
#include "../../objects/bvh_node.h"
#endif
#include "../../renderer/renderer.h"
#include "../../textures/hdr_texture.h"
#include "../../scenes/scene_registry.h"
#include "../../renderer/cuda/cuda_renderer.cuh"
#include "../../renderer/cuda/cuda_bvh.cuh"
#include "../../lights/directional_light.h"
#include "../../lights/area_light.h"
#include "../../materials/dielectric.h"
#include "../../materials/diffuse_light.h"
#include "../../materials/glossy.h"
#include "../../materials/lambertian.h"
#include "../../materials/metal.h"
#include "../../utils/image_writer.h"
#include "../../external/stbimagewrite/stb_image.h"

using Clock = std::chrono::steady_clock;
using Sec = std::chrono::duration<double>;

namespace {

void hr(char c = '-', int n = 133) { std::cout << std::string(n, c) << '\n'; }

std::string fmt_s(double s, int prec = 3) {
  std::ostringstream ss;
  ss << std::fixed << std::setprecision(prec) << s << " s";
  return ss.str();
}

// Set while stdout is muted. cuda_render reports CUDA errors with printf and then calls exit(1),
// so a muted failure would be invisible; this atexit hook says so on stderr.
bool g_stdout_muted = false;
void report_exit_while_muted() {
  if (g_stdout_muted)
    std::fprintf(stderr, "\n[benchmark] exited while renderer output was muted (likely a CUDA error); "
                         "rerun with --verbose to see it\n");
}

// Sends stdout (printf and std::cout alike) to the null device while alive. The CUDA renderer
// prints a progress line per batch; this keeps that console I/O out of the timed region.
class StdoutSilencer {
public:
  explicit StdoutSilencer(bool active) {
    if (!active) return;
    g_stdout_muted = true;
    std::cout.flush();
    std::fflush(stdout);
#ifdef _WIN32
    saved_ = _dup(_fileno(stdout));
    const int null_fd = _open("NUL", _O_WRONLY);
    if (saved_ >= 0 && null_fd >= 0) { _dup2(null_fd, _fileno(stdout)); _close(null_fd); }
#else
    saved_ = dup(fileno(stdout));
    const int null_fd = open("/dev/null", O_WRONLY);
    if (saved_ >= 0 && null_fd >= 0) { dup2(null_fd, fileno(stdout)); close(null_fd); }
#endif
  }
  ~StdoutSilencer() {
    if (saved_ < 0) return;
    std::cout.flush();
    std::fflush(stdout);
#ifdef _WIN32
    _dup2(saved_, _fileno(stdout));
    _close(saved_);
#else
    dup2(saved_, fileno(stdout));
    close(saved_);
#endif
    g_stdout_muted = false;
  }
  StdoutSilencer(const StdoutSilencer &) = delete;
  StdoutSilencer &operator=(const StdoutSilencer &) = delete;

private:
  int saved_ = -1;
};

std::vector<GpuLight> convert_lights(const std::vector<std::shared_ptr<Light>> &lights) {
  std::vector<GpuLight> out;
  for (const auto &l : lights) {
    GpuLight g{};
    if (auto *d = dynamic_cast<DirectionalLight *>(l.get())) {
      g.type = GpuLightType::DIRECTIONAL;
      g.direction = {(float)d->direction.x, (float)d->direction.y, (float)d->direction.z};
      g.color = {(float)d->color.x, (float)d->color.y, (float)d->color.z};
      g.intensity = (float)d->intensity;
    } else if (auto *s = dynamic_cast<SphereAreaLight *>(l.get())) {
      g.type = GpuLightType::SPHERE_AREA;
      g.position = {(float)s->center.x, (float)s->center.y, (float)s->center.z};
      g.radius = (float)s->radius;
      g.color = {(float)s->color.x, (float)s->color.y, (float)s->color.z};
      g.intensity = (float)s->intensity;
    }
    out.push_back(g);
  }
  return out;
}

GpuCamera convert_camera(const Camera &c) {
  GpuCamera gc{};
  gc.origin = {(float)c.origin.x, (float)c.origin.y, (float)c.origin.z};
  gc.lower_left_corner = {(float)c.lower_left_corner.x, (float)c.lower_left_corner.y, (float)c.lower_left_corner.z};
  gc.horizontal = {(float)c.horizontal.x, (float)c.horizontal.y, (float)c.horizontal.z};
  gc.vertical = {(float)c.vertical.x, (float)c.vertical.y, (float)c.vertical.z};
  gc.lens_radius = (float)c.lens_radius;
  return gc;
}

struct Options {
  std::string scene = "test";
  int spp = 0, depth = 0, width = 0, height = 0;  // 0 = keep the scene's own value
  int runs = 5;
  std::vector<std::string> paths{"cpumt", "gpu"};
  std::string baseline = "cpumt";
  std::string save_dir;
  std::string heatmap_dir;  // --heatmap: count BVH work per primary ray instead of timing
  std::string trace_dir;    // --trace-paths: record light paths instead of timing
  int warmup = 1;           // untimed warm-up runs per path (0 or 1)
  bool verbose = false;  // let the renderers print (progress lines etc.) during timed runs
};

// One timed (or warm-up) execution of a path.
struct RunTime {
  double setup_s = 0.0;   // BVH build (CPU paths) or flatten + BVH build (GPU path)
  double render_s = 0.0;  // render only (CPU paths) or the whole cuda_render call (GPU path)
};

struct Stats {
  double median = 0.0, min = 0.0, max = 0.0;
};

Stats stats_of(std::vector<double> v) {
  Stats s;
  if (v.empty()) return s;
  std::sort(v.begin(), v.end());
  const size_t n = v.size();
  s.median = (n % 2) ? v[n / 2] : 0.5 * (v[n / 2 - 1] + v[n / 2]);
  s.min = v.front();
  s.max = v.back();
  return s;
}

struct PathResult {
  std::string key, label, setup_label;
  std::vector<RunTime> runs;
  Stats setup, render;
  double msamples_per_s = 0.0;  // width * height * spp / median render seconds / 1e6
};

struct Context {
  const Options &opt;
  const SceneDesc &d;
  const Camera &cam;
  float *sky_data = nullptr;  // linear float RGB for the GPU, loaded once
  int sky_w = 0, sky_h = 0;
};

// Framebuffer of the most recent run of each path, for --save-dir.
std::vector<Vec3> g_last_cpu_fb;
std::vector<float> g_last_gpu_fb;

RunTime run_raw(const Context &c) {
  const SceneDesc &d = c.d;
  std::vector<Vec3> fb(size_t(d.width) * d.height, Vec3(0, 0, 0));
  const auto t0 = Clock::now();
  render_rows(0, d.height, d.width, d.height, d.samples_per_pixel, d.max_depth, c.cam, d.world, d.lights, fb);
  RunTime r;
  r.render_s = Sec(Clock::now() - t0).count();
  g_last_cpu_fb.swap(fb);
  return r;
}

RunTime run_cpu(const Context &c, bool multithreaded) {
  const SceneDesc &d = c.d;
  RunTime r;
  const auto t0 = Clock::now();
  auto bvh = d.build_bvh();
  r.setup_s = Sec(Clock::now() - t0).count();

  std::vector<Vec3> fb(size_t(d.width) * d.height, Vec3(0, 0, 0));
  const auto t1 = Clock::now();
  if (multithreaded)
    render_image(d.width, d.height, d.samples_per_pixel, d.max_depth, c.cam, *bvh, d.lights, fb);
  else
    render_rows(0, d.height, d.width, d.height, d.samples_per_pixel, d.max_depth, c.cam, *bvh, d.lights, fb);
  r.render_s = Sec(Clock::now() - t1).count();
  g_last_cpu_fb.swap(fb);
  return r;
}

RunTime run_gpu(const Context &c, bool quiet_setup, bool quiet_render) {
  const SceneDesc &d = c.d;
  RunTime r;

  FlatScene flat;
  {
    StdoutSilencer mute(quiet_setup);
    const auto t0 = Clock::now();
    flat = build_flat_scene(d.world);
    r.setup_s = Sec(Clock::now() - t0).count();
  }

  const std::vector<GpuLight> gpu_lights = convert_lights(d.lights);

  GpuScene host{};
  host.primitives = flat.primitives.data();
  host.num_primitives = (int)flat.primitives.size();
  host.bvh_nodes = flat.bvh_nodes.data();
  host.num_bvh_nodes = (int)flat.bvh_nodes.size();
  host.bvh_root = flat.root;
  host.materials = flat.materials.data();
  host.num_materials = (int)flat.materials.size();
  host.tex_data = flat.tex_data.empty() ? nullptr : flat.tex_data.data();
  host.textures = flat.textures.empty() ? nullptr : flat.textures.data();
  host.num_textures = (int)flat.textures.size();
  host.lights = nullptr;
  host.num_lights = (int)gpu_lights.size();
  host.sky = {};
  host.sky.intensity = d.sky_intensity;
  if (c.sky_data) {
    host.sky.enabled = true;
    host.sky.data = c.sky_data;
    host.sky.width = c.sky_w;
    host.sky.height = c.sky_h;
  }

  CudaRenderParams params{};
  params.width = d.width;
  params.height = d.height;
  params.samples_per_pixel = d.samples_per_pixel;
  params.max_depth = d.max_depth;
  params.camera = convert_camera(c.cam);

  std::vector<float> fb;
  {
    StdoutSilencer mute(quiet_render);
    // End to end: device allocation + upload, RNG init, every render batch, readback, frees.
    // An empty output path makes cuda_render skip its progressive PNG saves.
    const auto t1 = Clock::now();
    cuda_render(params, host, gpu_lights, fb, "");
    r.render_s = Sec(Clock::now() - t1).count();
  }
  g_last_gpu_fb.swap(fb);
  return r;
}

bool known_path(const std::string &p) { return p == "raw" || p == "cpu1" || p == "cpumt" || p == "gpu"; }

std::vector<std::string> split_list(const std::string &s) {
  std::vector<std::string> out;
  std::stringstream ss(s);
  std::string item;
  while (std::getline(ss, item, ','))
    if (!item.empty()) out.push_back(item);
  return out;
}

void usage() {
  std::cerr << "Usage: benchmark <scene> [--spp N] [--size WxH] [--depth N] [--runs N] [--warmup 0|1]\n"
               "                 [--paths cpu1,cpumt,gpu,raw] [--baseline PATH] [--save-dir DIR] [--verbose]\n"
               "                 [--heatmap DIR] [--trace-paths DIR]\n"
               "  defaults: --runs 5 --warmup 1 --paths cpumt,gpu --baseline cpumt (raw runs only when listed)\n"
               "  --heatmap DIR: no rendering; writes per-pixel BVH box/primitive test counts (PFM) to DIR\n"
               "  --trace-paths DIR: no rendering; writes the CPU integrator's light paths (CSV) to DIR\n";
}

bool parse_args(int argc, char *argv[], Options &o) {
  std::vector<std::string> positional;
  for (int i = 1; i < argc; ++i) {
    const std::string a = argv[i];
    const bool has_value = i + 1 < argc;
    if (a == "--spp" && has_value) o.spp = std::atoi(argv[++i]);
    else if (a == "--depth" && has_value) o.depth = std::atoi(argv[++i]);
    else if (a == "--runs" && has_value) o.runs = std::atoi(argv[++i]);
    else if (a == "--warmup" && has_value) o.warmup = std::atoi(argv[++i]);
    else if (a == "--heatmap" && has_value) o.heatmap_dir = argv[++i];
    else if (a == "--trace-paths" && has_value) o.trace_dir = argv[++i];
    else if (a == "--size" && has_value) {
      if (std::sscanf(argv[++i], "%dx%d", &o.width, &o.height) != 2 || o.width <= 0 || o.height <= 0) {
        std::cerr << "--size expects WIDTHxHEIGHT, e.g. --size 640x360\n";
        return false;
      }
    } else if (a == "--paths" && has_value) o.paths = split_list(argv[++i]);
    else if (a == "--baseline" && has_value) o.baseline = argv[++i];
    else if (a == "--save-dir" && has_value) o.save_dir = argv[++i];
    else if (a == "--verbose") o.verbose = true;
    else if (a == "--help" || a == "-h") { usage(); std::exit(0); }
    else if (a.rfind("--", 0) == 0) { std::cerr << "Unknown or incomplete option: " << a << "\n"; return false; }
    else positional.push_back(a);
  }
  if (!positional.empty()) o.scene = positional[0];
  if (o.runs < 1) { std::cerr << "--runs must be >= 1\n"; return false; }
  if (o.warmup < 0 || o.warmup > 1) { std::cerr << "--warmup must be 0 or 1\n"; return false; }
  if (!o.heatmap_dir.empty() || !o.trace_dir.empty()) o.paths = {"cpumt"};  // these modes never touch the GPU
  if (o.paths.empty()) { std::cerr << "--paths is empty\n"; return false; }
  for (const auto &p : o.paths)
    if (!known_path(p)) { std::cerr << "Unknown path '" << p << "' (choose from cpu1, cpumt, gpu, raw)\n"; return false; }
  return true;
}

std::string path_label(const std::string &key, unsigned threads) {
  if (key == "raw") return "raw   CPU, no BVH, 1 thread";
  if (key == "cpu1") return "cpu1  CPU, BVH, 1 thread";
  if (key == "cpumt") return "cpumt CPU, BVH, " + std::to_string(threads) + " threads";
  return "gpu   CUDA, end to end";
}

std::string setup_label(const std::string &key) {
  if (key == "raw") return "-";
  if (key == "gpu") return "flatten+BVH (CPU)";
  return "BVH build";
}

std::string range_str(const Stats &s) {
  std::ostringstream ss;
  ss << std::fixed << std::setprecision(3) << s.min << "-" << s.max;
  return ss.str();
}

// ---- --heatmap: BVH work per primary ray --------------------------------------------------
struct TraversalCount {
  uint32_t boxes = 0;  // bounding-box tests (one per node visited)
  uint32_t prims = 0;  // primitive intersection tests
};

void write_box(FILE *f, int depth, unsigned count, const AABB &b) {
  std::fprintf(f, "%d,%u,%.6g,%.6g,%.6g,%.6g,%.6g,%.6g\n", depth, count, b.minimum.x, b.minimum.y, b.minimum.z,
               b.maximum.x, b.maximum.y, b.maximum.z);
}

#ifdef RT_SAH_BVH
const char *kBvhTag = "sah";
// Every node of the flat tree with its depth; count = primitives in a leaf, 0 for internal nodes.
void dump_nodes(const BVH &bvh, FILE *f) {
  const auto &nodes = bvh.nodes();
  if (nodes.empty()) return;
  std::vector<std::pair<uint32_t, int>> todo{{0u, 0}};
  while (!todo.empty()) {
    const auto [i, depth] = todo.back();
    todo.pop_back();
    const BVHFlatNode &n = nodes[i];
    write_box(f, depth, n.count, n.box);
    if (n.count == 0) {
      todo.push_back({n.offset, depth + 1});
      todo.push_back({i + 1, depth + 1});
    }
  }
}
// The traversal of BVH::hit (objects/bvh.cpp), step for step, with counters added.
bool count_traversal(const BVH &bvh, const Ray &ray, double t_min, double t_max, TraversalCount &c) {
  bool hit_anything = false;
  double closest = t_max;
  HitRecord tmp;
  for (const auto &obj : bvh.unbounded()) {
    ++c.prims;
    if (obj->hit(ray, t_min, closest, tmp)) { hit_anything = true; closest = tmp.t; }
  }
  const auto &nodes = bvh.nodes();
  const auto &prims = bvh.primitives();
  if (nodes.empty()) return hit_anything;
  const Vec3 inv_dir(1.0 / ray.direction.x, 1.0 / ray.direction.y, 1.0 / ray.direction.z);
  const bool dir_negative[3] = {inv_dir.x < 0.0, inv_dir.y < 0.0, inv_dir.z < 0.0};
  uint32_t stack[BVH::kStackSize];
  int top = 0;
  uint32_t current = 0;
  while (true) {
    const BVHFlatNode &node = nodes[current];
    ++c.boxes;
    if (node.box.hit(ray.origin, inv_dir, t_min, closest)) {
      if (node.count > 0) {
        for (uint32_t i = node.offset; i < node.offset + node.count; ++i) {
          ++c.prims;
          if (prims[i]->hit(ray, t_min, closest, tmp)) { hit_anything = true; closest = tmp.t; }
        }
        if (top == 0) break;
        current = stack[--top];
      } else if (dir_negative[node.axis]) {
        stack[top++] = current + 1;
        current = node.offset;
      } else {
        stack[top++] = node.offset;
        current = current + 1;
      }
    } else {
      if (top == 0) break;
      current = stack[--top];
    }
  }
  return hit_anything;
}
#else
const char *kBvhTag = "v110";
// The traversal of v1.1.0's BVHNode::hit (recursive, left child first), with counters added.
bool count_node(const Hittable *h, const Ray &ray, double t_min, double t_max, HitRecord &rec, TraversalCount &c) {
  if (const auto *node = dynamic_cast<const BVHNode *>(h)) {
    ++c.boxes;
    if (!node->box.hit(ray, t_min, t_max)) return false;
    const bool hit_left = count_node(node->left.get(), ray, t_min, t_max, rec, c);
    const bool hit_right = count_node(node->right.get(), ray, t_min, hit_left ? rec.t : t_max, rec, c);
    return hit_left || hit_right;
  }
  ++c.prims;
  return h->hit(ray, t_min, t_max, rec);
}
bool count_traversal(const BVHNode &bvh, const Ray &ray, double t_min, double t_max, TraversalCount &c) {
  HitRecord rec;
  return count_node(&bvh, ray, t_min, t_max, rec, c);
}
// Every BVHNode with its depth; count = primitive children (1 or 2), 0 if both children are nodes.
void dump_node(const BVHNode &n, int depth, FILE *f) {
  const auto *l = dynamic_cast<const BVHNode *>(n.left.get());
  const auto *r = dynamic_cast<const BVHNode *>(n.right.get());
  const unsigned prims = (l ? 0u : 1u) + ((r || n.right == n.left) ? 0u : 1u);
  write_box(f, depth, prims, n.box);
  if (l) dump_node(*l, depth + 1, f);
  if (r) dump_node(*r, depth + 1, f);
}
void dump_nodes(const BVHNode &bvh, FILE *f) { dump_node(bvh, 0, f); }
#endif

// Grayscale little-endian PFM; rows bottom to top, which is also the framebuffer's row order.
bool write_pfm(const std::string &path, int w, int h, const std::vector<float> &v) {
  FILE *f = std::fopen(path.c_str(), "wb");
  if (!f) return false;
  std::fprintf(f, "Pf\n%d %d\n-1.0\n", w, h);
  const bool ok = std::fwrite(v.data(), sizeof(float), v.size(), f) == v.size();
  return (std::fclose(f) == 0) && ok;
}

struct Summary {
  double mean = 0, median = 0, p99 = 0, max = 0;
};
Summary summarize(std::vector<float> v) {
  Summary s;
  if (v.empty()) return s;
  double sum = 0;
  for (float x : v) sum += x;
  s.mean = sum / v.size();
  std::sort(v.begin(), v.end());
  s.median = v[v.size() / 2];
  s.p99 = v[std::min(v.size() - 1, size_t(0.99 * v.size()))];
  s.max = v.back();
  return s;
}

int run_heatmap(const Options &opt, const SceneDesc &d, const Camera &cam) {
  std::filesystem::create_directories(opt.heatmap_dir);
  const auto t0 = Clock::now();
  auto bvh = d.build_bvh();
  const double build_s = Sec(Clock::now() - t0).count();

  const int W = d.width, H = d.height;
  std::vector<float> boxes(size_t(W) * H), prims(size_t(W) * H);
  std::atomic<int> hits{0};
  std::atomic<int> next_row{0};
  auto worker = [&] {
    for (int j = next_row++; j < H; j = next_row++) {
      for (int i = 0; i < W; ++i) {
        // Same pixel -> (u, v) mapping as render_rows, at the pixel centre instead of a jitter.
        const Ray ray = cam.get_ray((i + 0.5) / W, (j + 0.5) / H);
        TraversalCount c;
        if (count_traversal(*bvh, ray, 0.001, 1e30, c)) ++hits;
        boxes[size_t(j) * W + i] = float(c.boxes);
        prims[size_t(j) * W + i] = float(c.prims);
      }
    }
  };
  const auto t1 = Clock::now();
  std::vector<std::thread> pool;
  const unsigned n = std::max(1u, std::thread::hardware_concurrency());
  for (unsigned k = 0; k < n; ++k) pool.emplace_back(worker);
  for (auto &t : pool) t.join();
  const double trace_s = Sec(Clock::now() - t1).count();

  const std::string stem = (std::filesystem::path(opt.heatmap_dir) / (opt.scene + "_" + kBvhTag)).string();
  bool ok = write_pfm(stem + "_boxes.pfm", W, H, boxes) && write_pfm(stem + "_prims.pfm", W, H, prims);
  if (FILE *f = std::fopen((stem + "_nodes.csv").c_str(), "w")) {  // node boxes, for drawing the tree
    std::fprintf(f, "depth,prims,minx,miny,minz,maxx,maxy,maxz\n");
    dump_nodes(*bvh, f);
    ok = (std::fclose(f) == 0) && ok;
  } else {
    ok = false;
  }
  const Summary sb = summarize(boxes), sp = summarize(prims);
  hr();
  std::cout << "  HEATMAP (" << kBvhTag << "): one primary ray per pixel centre, " << W << "x" << H << "\n";
  std::cout << std::fixed << std::setprecision(1);
  std::cout << "    BVH build " << fmt_s(build_s) << ", tracing " << fmt_s(trace_s) << " (" << n << " threads)\n";
  std::cout << "    box tests  per ray: mean " << sb.mean << ", median " << sb.median << ", p99 " << sb.p99
            << ", max " << sb.max << "\n";
  std::cout << "    prim tests per ray: mean " << sp.mean << ", median " << sp.median << ", p99 " << sp.p99
            << ", max " << sp.max << "\n";
  std::cout << "    rays that hit geometry: " << hits.load() << " / " << (W * H) << "\n";
  std::cout << "    " << (ok ? "wrote " : "FAILED to write ") << stem << "_boxes.pfm, _prims.pfm, _nodes.csv\n";
  std::cout << "HEAT-HEADER,scene,bvh,size,build_s,box_mean,box_median,box_p99,box_max,prim_mean,prim_median,"
               "prim_p99,prim_max,hit_rays\n";
  std::cout << std::setprecision(4) << "HEAT," << opt.scene << "," << kBvhTag << "," << W << "x" << H << ","
            << build_s << "," << sb.mean << "," << sb.median << "," << sb.p99 << "," << sb.max << "," << sp.mean
            << "," << sp.median << "," << sp.p99 << "," << sp.max << "," << hits.load() << "\n";
  return ok ? 0 : 1;
}

// ---- --trace-paths: record real light paths, for drawing them over a render ----------------
// Follows ray_color (renderer/renderer.h) from a grid of pixel centres: the same world.hit, the
// material's own scatter(), and direct_light's shadow rays (same origin offset, t range and
// blocker test). Nothing is shaded. Every hit, shadow ray and escape goes to a CSV, along with
// which stretches of it the camera can see, so a figure can draw hidden parts differently.
constexpr int kTraceCols = 64;        // candidate pixels across; rows follow the aspect ratio
constexpr int kTraceSamples = 4;      // paths per candidate pixel
constexpr int kVisSamples = 48;       // camera-visibility samples along each segment
constexpr double kDrawLength = 40.0;  // drawn length of rays that leave the scene (scene units)

// '1' where the camera sees the point, '0' where something lies in front of it.
template <class World>
std::string camera_visibility(const World &world, const Vec3 &eye, const Vec3 &a, const Vec3 &b) {
  std::string m(kVisSamples, '0');
  for (int k = 0; k < kVisSamples; ++k) {
    const Vec3 p = a + (b - a) * ((k + 0.5) / kVisSamples);
    HitRecord rec;
    m[k] = world.hit(Ray(eye, p - eye), 0.001, 0.999, rec) ? '0' : '1';
  }
  return m;
}

void trace_row(FILE *f, int id, int px, int py, const char *kind, int k, int light, const Vec3 &p, const Vec3 &a,
               const char *status, const std::string &vis) {
  std::fprintf(f, "%d,%d,%d,%s,%d,%d,%.6g,%.6g,%.6g,%.6g,%.6g,%.6g,%s,%s\n", id, px, py, kind, k, light, p.x, p.y, p.z,
               a.x, a.y, a.z, status, vis.c_str());
}

const char *material_name(const Material *m) {
  if (!m) return "none";
  if (dynamic_cast<const Lambertian *>(m)) return "lambertian";
  if (dynamic_cast<const Metal *>(m)) return "metal";
  if (dynamic_cast<const Glossy *>(m)) return "glossy";
  if (dynamic_cast<const Dielectric *>(m)) return "dielectric";
  if (dynamic_cast<const DiffuseLight *>(m)) return "diffuse_light";
  return "other";
}

// One path, step for step as ray_color takes it. Returns the number of surface hits.
template <class World>
int trace_one(FILE *f, int id, int px, int py, Ray r, const World &world, const LightList &lights, int max_depth,
              const Vec3 &eye) {
  Vec3 prev = eye;
  for (int k = 0; k < max_depth; ++k) {
    HitRecord rec;
    if (!world.hit(r, 0.001, 1e30, rec)) {  // escapes: ray_color returns the sky
      const Vec3 dir = r.direction.normalize();
      const Vec3 end = r.origin + dir * kDrawLength;
      trace_row(f, id, px, py, "escape", k, -1, end, dir, "sky", camera_visibility(world, eye, r.origin, end));
      return k;
    }
    trace_row(f, id, px, py, "hit", k, -1, rec.point, rec.normal, material_name(rec.mat),
              camera_visibility(world, eye, prev, rec.point));
    if (rec.mat->is_emissive()) { trace_row(f, id, px, py, "end", k, -1, rec.point, Vec3(0, 0, 0), "emissive", ""); return k + 1; }
    Ray scattered;
    Vec3 attenuation;
    if (!rec.mat->scatter(r, rec, attenuation, scattered)) {
      trace_row(f, id, px, py, "end", k, -1, rec.point, Vec3(0, 0, 0), "absorbed", "");
      return k + 1;
    }
    if (!rec.mat->is_specular()) {  // direct_light: one shadow ray per light
      for (size_t li = 0; li < lights.size(); ++li) {
        const LightSample ls = lights[li]->sample(rec.point);
        if (ls.pdf <= 0) continue;
        const Vec3 to_light = ls.point - rec.point;
        const double dist = to_light.norm();
        const Vec3 dir = to_light / dist;
        if (rec.normal.dot(dir) <= 0) {  // light behind the surface: no shadow ray is traced
          trace_row(f, id, px, py, "shadow", k, int(li), rec.point, dir, "away", "");
          continue;
        }
        HitRecord srec;
        const Ray shadow_ray(rec.point + rec.normal * 1e-4, dir);
        const bool blocked = world.hit(shadow_ray, 0.001, dist - 0.01, srec) && !srec.mat->is_emissive();
        const Vec3 end = blocked ? srec.point : rec.point + dir * std::min(dist, kDrawLength);
        trace_row(f, id, px, py, "shadow", k, int(li), end, dir, blocked ? "blocked" : "lit",
                  camera_visibility(world, eye, rec.point, end));
      }
    }
    prev = rec.point;
    r = scattered;
  }
  trace_row(f, id, px, py, "end", max_depth, -1, prev, Vec3(0, 0, 0), "depth", "");
  return max_depth;
}

int run_trace_paths(const Options &opt, const SceneDesc &d, const Camera &cam) {
  std::filesystem::create_directories(opt.trace_dir);
  auto bvh = d.build_bvh();
  const int W = d.width, H = d.height;
  const int cols = kTraceCols, rows = std::max(1, int(std::lround(double(kTraceCols) * H / W)));
  const std::string stem = (std::filesystem::path(opt.trace_dir) / opt.scene).string();

  bool ok = true;
  if (FILE *c = std::fopen((stem + "_camera.csv").c_str(), "w")) {  // enough to project a point to a pixel
    std::fprintf(c, "width,height,ox,oy,oz,llx,lly,llz,hx,hy,hz,vx,vy,vz\n");
    std::fprintf(c, "%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g\n", W, H, cam.origin.x,
                 cam.origin.y, cam.origin.z, cam.lower_left_corner.x, cam.lower_left_corner.y,
                 cam.lower_left_corner.z, cam.horizontal.x, cam.horizontal.y, cam.horizontal.z, cam.vertical.x,
                 cam.vertical.y, cam.vertical.z);
    ok = std::fclose(c) == 0;
  } else {
    ok = false;
  }
  FILE *f = std::fopen((stem + "_paths.csv").c_str(), "w");
  if (!f) { std::cerr << "cannot write " << stem << "_paths.csv\n"; return 1; }
  std::fprintf(f, "id,px,py,kind,k,light,x,y,z,ax,ay,az,status,vis\n");

  const auto t0 = Clock::now();
  int id = 0, escaped = 0;
  long long hits = 0;
  for (int row = 0; row < rows; ++row) {
    for (int col = 0; col < cols; ++col) {
      const int i = int((col + 0.5) * W / cols), j = int((row + 0.5) * H / rows);
      const int px = i, py = H - 1 - j;  // image coordinates: the PNG's top row is framebuffer row H-1
      for (int s = 0; s < kTraceSamples; ++s, ++id) {
        const Ray ray = cam.get_ray((i + 0.5) / W, (j + 0.5) / H);
        const int n = trace_one(f, id, px, py, ray, *bvh, d.lights, d.max_depth, cam.origin);
        hits += n;
        escaped += n < d.max_depth ? 1 : 0;
      }
    }
  }
  ok = (std::fclose(f) == 0) && ok;
  const double trace_s = Sec(Clock::now() - t0).count();
  hr();
  std::cout << "  TRACE-PATHS: " << id << " paths (" << cols << "x" << rows << " pixels x " << kTraceSamples
            << "), max depth " << d.max_depth << ", " << fmt_s(trace_s) << " on 1 thread\n";
  std::cout << std::fixed << std::setprecision(2) << "    mean surface hits per path " << double(hits) / id
            << "; paths that ended before the depth limit: " << escaped << "\n";
  std::cout << "    " << (ok ? "wrote " : "FAILED to write ") << stem << "_camera.csv, _paths.csv\n";
  return ok ? 0 : 1;
}

}  // namespace

int main(int argc, char *argv[]) {
  Options opt;
  if (!parse_args(argc, argv, opt)) { usage(); return 1; }
  std::atexit(report_exit_while_muted);
  const unsigned threads = std::max(1u, std::thread::hardware_concurrency());
  const bool want_gpu = std::find(opt.paths.begin(), opt.paths.end(), "gpu") != opt.paths.end();

  hr('=');
  std::cout << "  RAYTRACER BENCHMARK\n";
  hr('=');
#ifdef NDEBUG
  std::cout << "  Build      : optimised (NDEBUG)\n";
#else
  std::cout << "  Build      : WARNING - NDEBUG not set, this looks like a Debug build; timings are not meaningful\n";
#endif
  std::cout << "  CPU threads: " << threads << " (std::thread::hardware_concurrency)\n";

  // Create the CUDA context before anything is timed, so its cost is never counted.
  if (want_gpu) {
    const auto t0 = Clock::now();
    const cudaError_t err = cudaFree(0);
    const double init_s = Sec(Clock::now() - t0).count();
    int dev = 0;
    cudaDeviceProp prop{};
    if (err != cudaSuccess || cudaGetDevice(&dev) != cudaSuccess || cudaGetDeviceProperties(&prop, dev) != cudaSuccess) {
      std::cerr << "  [ERROR] CUDA initialisation failed: " << cudaGetErrorString(err) << "\n";
      return 1;
    }
    int rt = 0, drv = 0;
    cudaRuntimeGetVersion(&rt);
    cudaDriverGetVersion(&drv);
    std::cout << "  GPU        : " << prop.name << ", " << prop.multiProcessorCount << " SMs, "
              << (prop.totalGlobalMem >> 20) << " MiB, compute " << prop.major << "." << prop.minor << "\n";
    std::cout << "  CUDA       : runtime " << rt / 1000 << "." << (rt % 1000) / 10 << ", driver API " << drv / 1000
              << "." << (drv % 1000) / 10 << "; context init " << fmt_s(init_s) << " (not counted)\n";
  }

  std::cout << "  Scene      : " << opt.scene << "\n";
  SceneDesc d = SceneRegistry::build(opt.scene);
  if (d.world.objects.empty()) {
    std::cerr << "  [ERROR] Scene \"" << opt.scene << "\" not found or empty. Available:";
    for (auto &s : SceneRegistry::list()) std::cerr << "  " << s;
    std::cerr << "\n";
    return 1;
  }

  // Same behaviour as render: overrides go in before the camera is built (aspect = W / H).
  if (opt.spp > 0) d.samples_per_pixel = opt.spp;
  if (opt.depth > 0) d.max_depth = opt.depth;
  if (opt.width > 0 && opt.height > 0) { d.width = opt.width; d.height = opt.height; }
  const Camera cam = d.build_camera();

  std::cout << "  Primitives : " << d.world.objects.size() << "   lights: " << d.lights.size() << "\n";
  std::cout << "  Settings   : " << d.width << "x" << d.height << " @ " << d.samples_per_pixel << " spp, depth "
            << d.max_depth << "\n";
  if (!opt.heatmap_dir.empty()) return run_heatmap(opt, d, cam);
  if (!opt.trace_dir.empty()) return run_trace_paths(opt, d, cam);
  std::cout << "  Runs       : " << opt.warmup << " untimed warm-up + " << opt.runs << " timed per path\n";
  std::cout << "  Paths      :";
  for (const auto &p : opt.paths) std::cout << " " << p;
  std::cout << "\n";

  // Sky: the CPU reads a global texture, the GPU gets the float pixels. Loaded once, untimed.
  if (!d.sky_hdr_path.empty()) {
    auto hdr = std::make_shared<HdrTexture>(d.sky_hdr_path);
    if (hdr->data) { g_sky_texture = hdr; g_sky_intensity = d.sky_intensity; }
  }
  Context ctx{opt, d, cam};
  if (want_gpu && !d.sky_hdr_path.empty()) {
    int ch = 0;
    ctx.sky_data = stbi_loadf(d.sky_hdr_path.c_str(), &ctx.sky_w, &ctx.sky_h, &ch, 3);
  }

  if (!opt.save_dir.empty()) std::filesystem::create_directories(opt.save_dir);

  std::vector<PathResult> results;
  for (const auto &key : opt.paths) {
    PathResult pr;
    pr.key = key;
    pr.label = path_label(key, threads);
    pr.setup_label = setup_label(key);
    hr();
    std::cout << "  " << pr.label << "\n";

    auto run_once = [&](bool warmup) -> RunTime {
      if (key == "raw") return run_raw(ctx);
      if (key == "cpu1") return run_cpu(ctx, false);
      if (key == "cpumt") return run_cpu(ctx, true);
      // Warm-up prints the flatten summary (primitive/material/texture/BVH-node counts) once.
      return run_gpu(ctx, !warmup && !opt.verbose, !opt.verbose);
    };

    if (opt.warmup > 0) {
      const RunTime w = run_once(true);
      std::cout << "    warm-up      setup " << fmt_s(w.setup_s) << "   render " << fmt_s(w.render_s) << "  (not counted)\n";
    }
    for (int i = 0; i < opt.runs; ++i) {
      const RunTime r = run_once(false);
      pr.runs.push_back(r);
      std::cout << "    run " << std::setw(2) << (i + 1) << "/" << opt.runs << "    setup " << fmt_s(r.setup_s)
                << "   render " << fmt_s(r.render_s) << "\n";
      std::cout.flush();
    }

    std::vector<double> setups, renders;
    for (const auto &r : pr.runs) { setups.push_back(r.setup_s); renders.push_back(r.render_s); }
    pr.setup = stats_of(setups);
    pr.render = stats_of(renders);
    pr.msamples_per_s = double(d.width) * d.height * d.samples_per_pixel / pr.render.median / 1e6;

    if (!opt.save_dir.empty()) {
      const std::string file = (std::filesystem::path(opt.save_dir) / (opt.scene + "_" + key + ".png")).string();
      bool ok = false;
      if (key == "gpu") {
        std::vector<Vec3> img(size_t(d.width) * d.height);
        for (size_t i = 0; i < img.size(); ++i)
          img[i] = Vec3(g_last_gpu_fb[i * 3 + 0], g_last_gpu_fb[i * 3 + 1], g_last_gpu_fb[i * 3 + 2]);
        ok = save_png(file, d.width, d.height, img, 1);  // the GPU buffer is already the per-pixel mean
      } else {
        ok = save_png(file, d.width, d.height, g_last_cpu_fb, d.samples_per_pixel);  // CPU buffer holds sums
      }
      std::cout << "    image        " << (ok ? "saved " : "FAILED to save ") << file << "\n";
    }
    results.push_back(pr);
  }
  if (ctx.sky_data) stbi_image_free(ctx.sky_data);

  // Speedups only against a path that ran, and the table says which one.
  std::string base_key = opt.baseline;
  if (std::none_of(results.begin(), results.end(), [&](const PathResult &r) { return r.key == base_key; })) {
    std::cout << "  (baseline '" << base_key << "' was not run; using '" << results.front().key << "')\n";
    base_key = results.front().key;
  }
  double base_render = 0.0;
  for (const auto &r : results)
    if (r.key == base_key) base_render = r.render.median;

  std::cout << "\n";
  hr('=');
  std::cout << "  RESULTS - " << opt.scene << "   " << d.width << "x" << d.height << " @ " << d.samples_per_pixel
            << " spp, depth " << d.max_depth << ", " << d.world.objects.size() << " primitives, " << opt.runs
            << " timed runs (median, [min-max])\n";
  hr('=');
  std::cout << std::left << std::setw(32) << "  Path" << std::setw(19) << "Setup" << std::right << std::setw(10)
            << "median" << std::setw(16) << "[min-max]" << std::setw(12) << "Render" << std::setw(18) << "[min-max]"
            << std::setw(12) << "Msamples/s" << std::setw(14) << ("x vs " + base_key) << "\n";
  hr();
  for (const auto &r : results) {
    std::ostringstream sp;
    sp << std::fixed << std::setprecision(2) << base_render / r.render.median << "x";
    std::cout << std::left << std::setw(32) << ("  " + r.label) << std::setw(19) << r.setup_label << std::right
              << std::fixed << std::setprecision(3) << std::setw(10) << r.setup.median << std::setw(16)
              << range_str(r.setup) << std::setw(12) << r.render.median << std::setw(18) << range_str(r.render)
              << std::setprecision(3) << std::setw(12) << r.msamples_per_s << std::setw(14) << sp.str() << "\n";
  }
  hr();
  std::cout << "  Times in seconds. Setup  = CPU BVH build, or (gpu) CPU-side scene flatten + BVH build.\n"
               "  Render = CPU render only, or (gpu) the whole cuda_render call: upload, RNG init, kernels,\n"
               "           readback and frees (end to end). Msamples/s = W x H x spp / median render.\n"
               "  Speedup = median render time of '" << base_key << "' / median render time of the path.\n";
  hr('=');

  // One machine-readable line per path, for collecting results.
  std::cout << "CSV-HEADER,scene,path,size,spp,depth,primitives,runs,setup_med,setup_min,setup_max,"
               "render_med,render_min,render_max,msamples_per_s\n";
  for (const auto &r : results) {
    std::cout << "CSV," << opt.scene << "," << r.key << "," << d.width << "x" << d.height << ","
              << d.samples_per_pixel << "," << d.max_depth << "," << d.world.objects.size() << "," << opt.runs
              << std::fixed << std::setprecision(4) << "," << r.setup.median << "," << r.setup.min << ","
              << r.setup.max << "," << r.render.median << "," << r.render.min << "," << r.render.max << ","
              << std::setprecision(3) << r.msamples_per_s << "\n";
  }
  return 0;
}
