#pragma once

#include "shared/config.hpp"

#include <QImage>

namespace niricapture::ui {

void applyWatermark(QImage& image, const CaptureDefaults& defaults);

} // namespace niricapture::ui
