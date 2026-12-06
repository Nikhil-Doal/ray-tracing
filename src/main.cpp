// CPU path entry point
// Usage: ./render [scene_name] [output_path] [--spp N] [--size WxH] [--depth N]
// The flags override the scene's own settings, for quick previews and benchmarks.

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <string>
#include <vector>

#include "../core/vec3.h"
#include "../core/camera.h"
#include "../objects/bvh.h"
#include "../renderer/renderer.h"
#include "../utils/image_writer.h"
#include "../textures/hdr_texture.h"
#include "../scenes/scene_registry.h"

int main(int argc, char *argv[]) {
  // Flags can go anywhere; everything else is positional (scene name, then output path).
  std::vector<std::string> positional;
  int spp_override = 0, depth_override = 0, width_override = 0, height_override = 0;
  for (int i = 1; i < argc; ++i) {
    const std::string arg = argv[i];
    const bool has_value = i + 1 < argc;
    if (arg == "--spp" && has_value) {
      spp_override = std::atoi(argv[++i]);
    } else if (arg == "--depth" && has_value) {
      depth_override = std::atoi(argv[++i]);
    } else if (arg == "--size" && has_value) {
      if (std::sscanf(argv[++i], "%dx%d", &width_override, &height_override) != 2) {
        std::cerr << "--size expects WIDTHxHEIGHT, e.g. --size 640x360\n";
        return 1;
      }
    } else if (arg.rfind("--", 0) == 0) {
      std::cerr << "Unknown or incomplete option: " << arg << "\n"
                << "Usage: render [scene] [output.png] [--spp N] [--size WxH] [--depth N]\n";
      return 1;
    } else {
      positional.push_back(arg);
    }
  }
  const std::string scene_name  = positional.size() > 0 ? positional[0] : "random_spheres";
  const std::string output_path = positional.size() > 1 ? positional[1] : "../../image.png";

  std::cout << "Available scenes:";
  for (auto &s : SceneRegistry::list()) std::cout << " " << s;
  std::cout << "\n";

  std::cout << "Building scene: " << scene_name << "\n";
  SceneDesc desc = SceneRegistry::build(scene_name);

  if (desc.world.objects.empty()) {
    std::cerr << "Scene has no objects, aborting.\n";
    return 1;
  }

  // HDR sky setup
  if (!desc.sky_hdr_path.empty()) {
    auto hdr = std::make_shared<HdrTexture>(desc.sky_hdr_path);
    if (hdr->data) {
      g_sky_texture = hdr;
      g_sky_intensity = desc.sky_intensity;
      std::cout << "Sky HDR active: " << hdr->width << "x" << hdr->height
                << ", intensity=" << g_sky_intensity << "\n";
    } else {
      std::cerr << "Sky HDR failed to load, using gradient fallback\n";
    }
  }

  // Apply overrides before the camera is built: its aspect ratio comes from width / height.
  if (spp_override > 0) desc.samples_per_pixel = spp_override;
  if (depth_override > 0) desc.max_depth = depth_override;
  if (width_override > 0 && height_override > 0) {
    desc.width = width_override;
    desc.height = height_override;
  }

  auto bvh = desc.build_bvh();
  Camera camera = desc.build_camera();

  int W = desc.width;
  int H = desc.height;
  int spp = desc.samples_per_pixel;

  std::cout << "Rendering " << W << "x" << H << " @ " << spp << " spp, depth " << desc.max_depth << "\n";

  std::vector<Vec3> framebuffer(W * H);
  const auto start = std::chrono::steady_clock::now();
  render_image(W, H, spp, desc.max_depth, camera, *bvh, desc.lights, framebuffer);
  const double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
  save_png(output_path, W, H, framebuffer, spp);

  std::cout << "Rendered in " << seconds << " s\n";
  std::cout << "Saved " << output_path << "\n";
  return 0;
}