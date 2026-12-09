#include "plugin/window_stream_control.hpp"

#include <nlohmann/json.hpp>

#include <cassert>
#include <string>

namespace {

std::string start(std::string extra = "\"fps\":60") {
    return "{\"id\":\"test-1\",\"mode\":\"window\",\"windowAddress\":\"0x123\",\"socketPath\":\"/tmp/niricapture-1/stream.sock\"" +
        (extra.empty() ? "" : "," + extra) + ",\"defaults\":{\"mode\":\"window\",\"windowBackground\":\"transparent\",\"windowBorder\":\"keep\",\"windowShadow\":\"keep\"}}";
}

void validAndDefaultFps() {
    const auto explicitRate = niricapture::decodeWindowStreamStartControl(start());
    assert(explicitRate && explicitRate->fps == 60);
    const auto defaultRate = niricapture::decodeWindowStreamStartControl(start(""));
    assert(defaultRate && defaultRate->fps == 60);
}

void selectsExplicitGpuTransportWithoutChangingCpuRequests() {
    const auto cpu = niricapture::decodeWindowStreamStartControl(start());
    assert(cpu && cpu->transport == niricapture::WindowStreamTransport::Cpu);

    auto gpuJson = nlohmann::ordered_json::parse(start());
    gpuJson["mode"] = "window-gpu";
    const auto gpu = niricapture::decodeWindowStreamStartControl(gpuJson.dump());
    assert(gpu && gpu->transport == niricapture::WindowStreamTransport::Gpu);

    gpuJson["mode"] = "auto";
    assert(!niricapture::decodeWindowStreamStartControl(gpuJson.dump()));
}

void rejectsMalformedTypesAndRanges() {
    for (const char* key : {"id", "mode", "windowAddress", "socketPath", "defaults"}) {
        auto json = nlohmann::ordered_json::parse(start());
        json[key] = 1;
        assert(!niricapture::decodeWindowStreamStartControl(json.dump()));
    }
    for (const char* key : {"mode", "windowBackground", "windowBorder", "windowShadow"}) {
        auto json = nlohmann::ordered_json::parse(start());
        json["defaults"][key] = 1;
        assert(!niricapture::decodeWindowStreamStartControl(json.dump()));
    }
    for (const auto& fps : {"-1", "0", "1001", "18446744073709551615", "1.5", "\"60\""}) {
        const auto decoded = niricapture::decodeWindowStreamStartControl(start("\"fps\":" + std::string(fps)));
        assert(!decoded);
    }
}

void rejectsDuplicatesUnknownAndInvalidIdentity() {
    assert(!niricapture::decodeWindowStreamStartControl(
        "{\"id\":\"test-1\",\"id\":\"other\",\"mode\":\"window\",\"windowAddress\":\"0x123\",\"socketPath\":\"/tmp/x\",\"defaults\":{\"mode\":\"window\",\"windowBackground\":\"transparent\",\"windowBorder\":\"keep\",\"windowShadow\":\"keep\"}}"));
    assert(!niricapture::decodeWindowStreamStartControl(
        "{\"id\":\"test-1\",\"mode\":\"window\",\"windowAddress\":\"0x123\",\"socketPath\":\"/tmp/x\",\"defaults\":{\"mode\":\"window\",\"mode\":\"window\",\"windowBackground\":\"transparent\",\"windowBorder\":\"keep\",\"windowShadow\":\"keep\"}}"));
    assert(!niricapture::decodeWindowStreamStartControl(start("\"extra\":1")));
    auto unknownDefault = nlohmann::ordered_json::parse(start());
    unknownDefault["defaults"]["extra"] = 1;
    assert(!niricapture::decodeWindowStreamStartControl(unknownDefault.dump()));
    auto badAddress = start();
    badAddress.replace(badAddress.find("0x123"), 5, "0xnope");
    assert(!niricapture::decodeWindowStreamStartControl(badAddress));
    auto badId = start();
    badId.replace(badId.find("test-1"), 6, "bad_id");
    assert(!niricapture::decodeWindowStreamStartControl(badId));
}

void validatesStopShape() {
    assert(niricapture::decodeWindowStreamStopControl("{\"streamId\":\"test-1\"}") == "test-1");
    assert(!niricapture::decodeWindowStreamStopControl("{\"streamId\":1}"));
    assert(!niricapture::decodeWindowStreamStopControl("{\"streamId\":\"test-1\",\"extra\":true}"));
    assert(!niricapture::decodeWindowStreamStopControl("{\"streamId\":\"test-1\",\"streamId\":\"other\"}"));
}

} // namespace

int main() {
    validAndDefaultFps();
    selectsExplicitGpuTransportWithoutChangingCpuRequests();
    rejectsMalformedTypesAndRanges();
    rejectsDuplicatesUnknownAndInvalidIdentity();
    validatesStopShape();
}
