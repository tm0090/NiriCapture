// Niri screenshot launcher.
//
// Queries the running niri compositor, builds a CaptureSession matching the
// shared protocol, and launches niricapture-ui with it. All annotation,
// save, clipboard, thumbnail and OCR behaviour lives in the UI; this helper
// only provides the Niri-specific capture metadata.

#include <nlohmann/json.hpp>

#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <optional>
#include <random>
#include <sstream>
#include <string>
#include <string_view>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>
#include <vector>

namespace {

using Json = nlohmann::json;
namespace fs = std::filesystem;

struct OutputInfo {
    std::string name;
    int x = 0;
    int y = 0;
    int width = 0;
    int height = 0;
    double scale = 1.0;
    int transform = 0;
    bool focused = false;
};

struct WindowInfo {
    long long id = -1;
    std::string title;
    std::string appId;
    int logicalWidth = 0;
    int logicalHeight = 0;
    bool focused = false;
};

std::string runCommand(const std::string& command) {
    std::string output;
    FILE* pipe = popen(command.c_str(), "r");
    if (!pipe)
        return output;
    std::array<char, 8192> buffer{};
    while (std::fgets(buffer.data(), static_cast<int>(buffer.size()), pipe))
        output.append(buffer.data());
    pclose(pipe);
    return output;
}

std::optional<Json> runJson(const std::string& command) {
    const auto text = runCommand(command + " 2>/dev/null");
    if (text.empty())
        return std::nullopt;
    const auto parsed = Json::parse(text, nullptr, false);
    if (parsed.is_discarded())
        return std::nullopt;
    return parsed;
}

int transformIndex(std::string_view value) {
    if (value == "90")
        return 1;
    if (value == "180")
        return 2;
    if (value == "270")
        return 3;
    if (value == "Flipped")
        return 4;
    if (value == "Flipped90")
        return 5;
    if (value == "Flipped180")
        return 6;
    if (value == "Flipped270")
        return 7;
    return 0;
}

int intValue(const Json& object, const char* key, int fallback = 0) {
    const auto it = object.find(key);
    if (it == object.end() || !it->is_number())
        return fallback;
    return it->get<int>();
}

double doubleValue(const Json& object, const char* key, double fallback = 0.0) {
    const auto it = object.find(key);
    if (it == object.end() || !it->is_number())
        return fallback;
    return it->get<double>();
}

std::string stringValue(const Json& object, const char* key) {
    const auto it = object.find(key);
    if (it == object.end() || !it->is_string())
        return {};
    return it->get<std::string>();
}

std::optional<std::string> focusedOutputName() {
    const auto focused = runJson("niri msg --json focused-output");
    if (!focused || !focused->is_object())
        return std::nullopt;
    const auto name = stringValue(*focused, "name");
    if (name.empty())
        return std::nullopt;
    return name;
}

std::vector<OutputInfo> queryOutputs() {
    std::vector<OutputInfo> outputs;
    const auto parsed = runJson("niri msg --json outputs");
    if (!parsed || !parsed->is_object())
        return outputs;

    const auto focused = focusedOutputName();
    for (auto it = parsed->begin(); it != parsed->end(); ++it) {
        if (!it.value().is_object())
            continue;
        const auto& value = it.value();
        const auto logical = value.find("logical");
        if (logical == value.end() || !logical->is_object())
            continue;

        OutputInfo output;
        output.name = it.key();
        output.x = intValue(*logical, "x");
        output.y = intValue(*logical, "y");
        output.width = intValue(*logical, "width");
        output.height = intValue(*logical, "height");
        output.scale = doubleValue(*logical, "scale", 1.0);
        output.transform = transformIndex(stringValue(*logical, "transform"));
        output.focused = focused && *focused == output.name;
        if (output.width > 0 && output.height > 0)
            outputs.push_back(std::move(output));
    }
    return outputs;
}

Json geometryJson(const OutputInfo& output) {
    return Json{
        {"x", output.x},
        {"y", output.y},
        {"width", output.width},
        {"height", output.height},
    };
}

Json monitorJson(const OutputInfo& output, const std::string& artifactPath, int artifactWidth, int artifactHeight) {
    return Json{
        {"name", output.name},
        {"geometry", geometryJson(output)},
        {"scale", output.scale},
        {"transform", output.transform},
        {"focused", output.focused},
        {"hdrCapable", false},
        {"hdrActive", false},
        {"artifactFormat", artifactPath.empty() ? "rgba8" : "png"},
        {"artifactReferenceNits", 80.0},
        {"artifactPath", artifactPath},
        {"artifactWidth", artifactWidth},
        {"artifactHeight", artifactHeight},
        {"artifactTopDown", true},
        {"cursorArtifactPath", ""},
        {"cursorArtifactWidth", 0},
        {"cursorArtifactHeight", 0},
        {"cursorArtifactTopDown", true},
    };
}

std::string makeSessionId() {
    const auto now = std::chrono::steady_clock::now().time_since_epoch().count();
    std::random_device random;
    std::mt19937_64 rng(static_cast<std::uint64_t>(now) ^ (static_cast<std::uint64_t>(random()) << 32U));
    std::ostringstream out;
    out << std::hex << now << "-" << rng();
    return out.str();
}

std::string runtimeRoot() {
    for (const auto* base : {"/dev/shm", "/tmp"}) {
        const auto path = std::string(base) + "/niricapture-" + std::to_string(geteuid());
        if (mkdir(path.c_str(), 0700) < 0 && errno != EEXIST)
            continue;
        struct stat st {};
        if (lstat(path.c_str(), &st) == 0 && S_ISDIR(st.st_mode) && st.st_uid == geteuid() && (st.st_mode & 0777) == 0700)
            return path;
    }
    return {};
}

std::string runtimeFile(const std::string& prefix, const std::string& suffix) {
    const auto root = runtimeRoot();
    if (root.empty())
        return {};
    return root + "/" + prefix + "-" + std::to_string(getpid()) + "-" +
        std::to_string(std::chrono::duration_cast<std::chrono::microseconds>(
            std::chrono::steady_clock::now().time_since_epoch()).count()) + suffix;
}

std::pair<int, int> pngSize(const std::string& path) {
    std::ifstream file(path, std::ios::binary);
    if (!file)
        return {0, 0};
    std::array<unsigned char, 33> header{};
    file.read(reinterpret_cast<char*>(header.data()), static_cast<std::streamsize>(header.size()));
    if (file.gcount() < 24)
        return {0, 0};
    static constexpr unsigned char signature[8] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'};
    if (std::memcmp(header.data(), signature, sizeof(signature)) != 0 || std::memcmp(header.data() + 12, "IHDR", 4) != 0)
        return {0, 0};
    const auto readBigEndian = [&](std::size_t offset) {
        return (static_cast<int>(header[offset]) << 24) | (static_cast<int>(header[offset + 1]) << 16) |
            (static_cast<int>(header[offset + 2]) << 8) | static_cast<int>(header[offset + 3]);
    };
    return {readBigEndian(16), readBigEndian(20)};
}

// niri writes screenshot-window output asynchronously after the action
// returns, so wait briefly for a complete PNG header.
std::pair<int, int> waitForPng(const std::string& path, int timeoutMs = 8000) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeoutMs);
    while (std::chrono::steady_clock::now() < deadline) {
        const auto size = pngSize(path);
        if (size.first > 0 && size.second > 0)
            return size;
        usleep(25000);
    }
    return {0, 0};
}

std::optional<WindowInfo> pickWindow() {
    const auto text = runCommand("niri msg --json pick-window 2>/dev/null");
    if (text.empty())
        return std::nullopt;
    const auto parsed = Json::parse(text, nullptr, false);
    if (parsed.is_discarded() || !parsed.is_object())
        return std::nullopt;

    WindowInfo window;
    const auto id = parsed.find("id");
    if (id == parsed.end() || !id->is_number())
        return std::nullopt;
    window.id = id->get<long long>();
    window.title = stringValue(parsed, "title");
    window.appId = stringValue(parsed, "app_id");
    window.focused = parsed.value("is_focused", false);
    const auto layout = parsed.find("layout");
    if (layout != parsed.end() && layout->is_object()) {
        const auto size = layout->find("window_size");
        if (size != layout->end() && size->is_array() && size->size() == 2) {
            window.logicalWidth = (*size)[0].get<int>();
            window.logicalHeight = (*size)[1].get<int>();
        }
    }
    return window;
}

std::string uiPath(const std::string& overridePath) {
    if (!overridePath.empty())
        return overridePath;
    if (const char* env = std::getenv("NIRICAPTURE_UI"); env && *env)
        return env;

    std::error_code error;
    const auto self = fs::read_symlink("/proc/self/exe", error);
    if (!error) {
        const auto sibling = self.parent_path() / "niricapture-ui";
        if (fs::exists(sibling, error))
            return sibling.string();
    }
    return "niricapture-ui";
}

int launchUi(const std::string& ui, const Json& session, bool dryRun, bool quickCapture = false) {
    const auto json = session.dump(-1, ' ', false, Json::error_handler_t::replace);
    if (dryRun) {
        std::cout << json << '\n';
        return 0;
    }

    std::vector<std::string> args{ui, "--session-json", json};
    // A window capture is already complete once the picker returns, so skip the
    // selection overlay and open the annotation editor directly. On niri that
    // editor is where the capture waits for the user to save or cancel.
    if (quickCapture)
        args.push_back("--quick");
    std::vector<char*> argv;
    argv.reserve(args.size() + 1);
    for (auto& arg : args)
        argv.push_back(arg.data());
    argv.push_back(nullptr);

    execvp(ui.c_str(), argv.data());
    std::cerr << "niricapture: failed to launch " << ui << ": " << std::strerror(errno) << '\n';
    return 1;
}

Json defaultsJson(const std::string& mode, const std::string& overlayScope) {
    return Json{
        {"mode", mode},
        {"overlayScope", overlayScope},
        {"fullscreenScope", "all"},
        {"save", true},
        {"clipboard", true},
        {"showThumbnail", true},
        {"screenshotNotification", true},
        {"includeCursor", false},
        {"showHdrControl", false},
        {"fushionMode", false},
        {"selectionGuides", true},
        {"captureFullscreenClientsAsMonitor", false},
        {"dynamicWindowMetadata", true},
        {"windowWheelScroll", false},
        {"saveDir", "$XDG_PICTURES_DIR/Screenshots"},
        {"screenshotFormat", "png"},
        {"filenameTemplate", "Screenshot-%Y-%m-%d-%H%M%S.png"},
        {"language", "auto"},
        {"inPlaceEditToolbar", false},
        {"rememberSettings", false},
        {"allowQuick", false},
        {"confirmBeforeCapture", false},
        {"notificationBackend", "system"},
        {"notificationTitleTemplate", "Screenshot captured"},
        {"notificationBodyTemplate", "Saved {filename} ({window_title})"},
        {"fullscreenPreviewRounding", "auto"},
    };
}

Json sessionJson(const std::string& mode, const std::string& overlayScope, const std::vector<Json>& monitors,
                 const std::vector<Json>& windows, const std::optional<Json>& filenameMetadata = std::nullopt,
                 int scrollVersion = 0) {
    Json session{
        {"id", makeSessionId()},
        {"defaults", defaultsJson(mode, overlayScope)},
        {"regionCaptureAvailable", true},
        {"scrollSessionVersion", scrollVersion},
        {"monitors", monitors},
        {"windows", windows},
    };
    if (filenameMetadata)
        session["filenameMetadata"] = *filenameMetadata;
    return session;
}

void printUsage() {
    std::cerr <<
        "Usage: niricapture [region|fullscreen|window|scroll] [options]\n"
        "\n"
        "Commands:\n"
        "  region       Select a screen region (default)\n"
        "  fullscreen   Capture the whole desktop\n"
        "  window       Pick a window and capture it\n"
        "  scroll       Scrolling capture (not implemented yet)\n"
        "\n"
        "Options:\n"
        "  --output NAME       Restrict to one output\n"
        "  --current-output    Restrict to the focused output\n"
        "  --cursor            Include the mouse cursor\n"
        "  --ui PATH           Path to the UI helper\n"
        "  --dry-run           Print the session JSON instead of launching\n"
        "  --version           Show version\n"
        "  -h, --help          Show this help\n";
}

void printVersion() {
    std::cout << "niricapture " NIRICAPTURE_VERSION "\n";
}

} // namespace

int main(int argc, char** argv) {
    std::string command = "region";
    std::string outputName;
    std::string uiOverride;
    bool currentOutput = false;
    bool includeCursor = false;
    bool dryRun = false;

    std::vector<std::string> positional;
    for (int i = 1; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "-h" || arg == "--help") {
            printUsage();
            return 0;
        }
        if (arg == "--version") {
            printVersion();
            return 0;
        }
        if (arg == "--output" && i + 1 < argc) {
            outputName = argv[++i];
        } else if (arg == "--current-output") {
            currentOutput = true;
        } else if (arg == "--cursor") {
            includeCursor = true;
        } else if (arg == "--ui" && i + 1 < argc) {
            uiOverride = argv[++i];
        } else if (arg == "--dry-run") {
            dryRun = true;
        } else if (!arg.empty() && arg[0] == '-') {
            std::cerr << "niricapture: unknown option " << arg << '\n';
            printUsage();
            return 2;
        } else {
            positional.push_back(arg);
        }
    }
    if (!positional.empty())
        command = positional.front();

    if (command != "region" && command != "fullscreen" && command != "window" && command != "scroll") {
        std::cerr << "niricapture: unknown command " << command << '\n';
        printUsage();
        return 2;
    }
    if (command == "scroll") {
        std::cerr << "niricapture: scrolling capture is not implemented yet\n";
        return 2;
    }

    if (currentOutput) {
        const auto focused = focusedOutputName();
        if (!focused) {
            std::cerr << "niricapture: could not determine the focused output\n";
            return 1;
        }
        outputName = *focused;
    }

    auto outputs = queryOutputs();
    if (outputs.empty()) {
        std::cerr << "niricapture: no outputs reported by niri (is NIRI_SOCKET set?)\n";
        return 1;
    }
    if (!outputName.empty()) {
        const auto found = std::find_if(outputs.begin(), outputs.end(), [&](const OutputInfo& output) {
            return output.name == outputName;
        });
        if (found == outputs.end()) {
            std::cerr << "niricapture: unknown output " << outputName << '\n';
            return 1;
        }
        const OutputInfo selected = *found;
        outputs.clear();
        outputs.push_back(selected);
    }

    const auto ui = uiPath(uiOverride);

    if (command == "window") {
        const auto window = pickWindow();
        if (!window) {
            std::cerr << "niricapture: no window selected\n";
            return 1;
        }

        const auto path = runtimeFile("niricapture-window", ".png");
        if (path.empty()) {
            std::cerr << "niricapture: no private runtime directory available\n";
            return 1;
        }
        const auto capture = "niri msg action screenshot-window --id " + std::to_string(window->id) +
            " --path '" + path + "' -d true -p " + std::string(includeCursor ? "true" : "false");
        const int status = std::system(capture.c_str());
        if (status != 0) {
            std::cerr << "niricapture: niri window capture failed\n";
            return 1;
        }

        auto [imageWidth, imageHeight] = waitForPng(path);
        if (imageWidth <= 0 || imageHeight <= 0) {
            std::cerr << "niricapture: niri did not write a window image\n";
            return 1;
        }
        const int logicalWidth = window->logicalWidth > 0 ? window->logicalWidth : imageWidth;
        const int logicalHeight = window->logicalHeight > 0 ? window->logicalHeight : imageHeight;

        OutputInfo canvas;
        canvas.name = "window";
        canvas.width = logicalWidth;
        canvas.height = logicalHeight;
        canvas.focused = true;

        Json metadata{
            {"windowClass", window->appId},
            {"windowTitle", window->title},
        };
        const auto session = sessionJson("fullscreen", "fix",
            {monitorJson(canvas, path, imageWidth, imageHeight)}, {}, metadata, 0);
        return launchUi(ui, session, dryRun, true);
    }

    std::vector<Json> monitors;
    monitors.reserve(outputs.size());
    for (const auto& output : outputs)
        monitors.push_back(monitorJson(output, {}, 0, 0));

    Json session = sessionJson(command, "all", monitors, {});
    if (includeCursor)
        session["defaults"]["includeCursor"] = true;

    return launchUi(ui, session, dryRun);
}
