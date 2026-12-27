import "./flex/server.flex";

// Source mode reads the working tree. flex/build.sh links the same application
// with embedded snapshots so the distributed executable can run anywhere.
fn pupler_resource(path, type) { return mono_resource_file(path, type); }
