#include "bake.hpp"
#include <fstream>
#include <iostream>
#include <stdexcept>

using namespace h3nav;
namespace {
using Input = std::ifstream;
template <class T> T read(Input &in) {
    T value{};
    in.read(reinterpret_cast<char *>(&value), sizeof(value));
    return value;
}
void triangles(Input &in, std::vector<Triangle> &tris) {
    const auto count = read<uint32_t>(in);
    if (count > 10000000)
        throw std::runtime_error("unexpected triangle count");
    tris.resize(count);
    in.read(reinterpret_cast<char *>(tris.data()), tris.size() * sizeof(Triangle));
}
std::vector<Vec3> points(std::istream &in, unsigned count) {
    std::vector<Vec3> result(count);
    for (auto &p : result)
        in >> p.x >> p.y >> p.z;
    return result;
}
} // namespace
int main(int argc, char **argv) try {
    if (argc != 4)
        throw std::runtime_error("usage: navmesh_build geometry.bin scenario.txt output.nav");
    Geometry geo;
    Agent agent{};
    BakeSettings settings;
    Mesh mesh;
    Input input(argv[1], std::ios::binary);
    input.exceptions(std::ios::badbit | std::ios::failbit);
    if (read<uint32_t>(input) != 0x31495254)
        throw std::runtime_error("invalid triangle file");
    triangles(input, geo.triangles);
    triangles(input, geo.barriers);
    Input scenario(argv[2]);
    if (!scenario)
        throw std::runtime_error("could not open scenario");
    std::string record;
    LaunchPath *launch = nullptr;
    while (scenario >> record) {
        if (record == "agent") {
            scenario >> agent.radius >> agent.height >> agent.step >> agent.slopeDegrees >>
                agent.jumpVelocity >> agent.runSpeed >> agent.gravity >> agent.airAcceleration;
        } else if (record == "grid") {
            scenario >> settings.cellSize >> settings.cellHeight >> settings.tileCells;
        } else if (record == "marker") {
            std::string kind;
            scenario >> kind;
            auto position = points(scenario, 1)[0];
            std::string source;
            std::getline(scenario, source);
            if (!source.empty() && source.front() == ' ')
                source.erase(0, 1);
            mesh.markers.push_back({kind, position, source});
        } else if (record == "teleport") {
            auto p = points(scenario, 2);
            geo.teleporters.push_back({p[0], p[1]});
        } else if (record == "launch" || record == "launch_alt") {
            if (record == "launch") {
                geo.launchers.emplace_back();
                launch = &geo.launchers.back().primary;
            } else {
                if (geo.launchers.empty())
                    throw std::runtime_error("launch_alt without a launcher");
                launch = &geo.launchers.back().alternatives.emplace_back();
            }
            auto p = points(scenario, 3);
            *launch = {p[0], p[1], p[2], {}};
        } else if (record == "trace") {
            unsigned n;
            scenario >> n;
            if (!scenario || n > 240 || !launch)
                throw std::runtime_error("invalid launch trace");
            launch->trace = points(scenario, n);
        } else if (record == "turret") {
            auto p = points(scenario, 5);
            float minimum = 0;
            scenario >> minimum;
            geo.turretZones.push_back({{p[0], p[1], p[2], p[3]}, p[4], minimum});
        } else if (record == "exclude" || record == "safe") {
            auto p = points(scenario, 4);
            auto &boxes = record == "safe" ? geo.safeVolumes : geo.exclusions;
            boxes.push_back({p[0], p[1], p[2], p[3]});
        } else
            throw std::runtime_error("invalid scenario record " + record);
        if (!scenario)
            throw std::runtime_error("incomplete scenario record " + record);
    }
    bake(geo, agent, mesh, settings);
    save(mesh, argv[3]);
    return 0;
} catch (const std::exception &e) {
    std::cerr << e.what() << '\n';
    return 1;
}
