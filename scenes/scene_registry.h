#pragma once

#include "scene_desc.h"
#include <functional>
#include <map>
#include <string>
#include <vector>

// A scene builder is a function that fills a SceneDesc.
using SceneBuilder = std::function<SceneDesc()>;

class SceneRegistry {
public:
  // Register a named scene. Call from scene_*.cpp files.
  static void add(const std::string &name, SceneBuilder builder);

  // Build a scene by name. Returns nullopt-like empty SceneDesc on failure.
  static SceneDesc build(const std::string &name);

  // List all registered scene names.
  static std::vector<std::string> list();

private:
  static std::map<std::string, SceneBuilder> &registry();
};

// implement automatic scene registration
#define RT_CONCAT_IMPL(a, b) a##b
#define RT_CONCAT(a, b) RT_CONCAT_IMPL(a, b)
#define REGISTER_SCENE(name, func) [[maybe_unused]] static const bool RT_CONCAT(rt_scene_registered_, __COUNTER__) = (SceneRegistry::add((name), (func)), true)