module window
version 0.1.0
vertex 0.1

@cfg(target_os = "macos") require darwin git https://github.com/vertex-language/darwin
@cfg(target_os = "windows") require windows git https://github.com/vertex-language/windows
