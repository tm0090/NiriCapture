// Niri scrolling capture.
//
// The Hyprland plugin streams pre-stitched scroll frames from the compositor.
// Niri has no such capture plugin, so this controller uses a simple, portable
// approach: when the user first scrolls inside the selected area the overlay is
// hidden, the pointer therefore reaches the application underneath, and grim
// is polled for new frames while the user scrolls. Capture ends shortly after
// scrolling stops and the regular annotation editor is shown again.

#include "ui/scroll_capture.hpp"
#include "ui/clipboard_utils.hpp"
#include "ui/thumbnail_style.hpp"
#include "ui/timing.hpp"

#include <QCoreApplication>
#include <QCloseEvent>
#include <QElapsedTimer>
#include <QGuiApplication>
#include <QImage>
#include <QProcess>
#include <QPushButton>
#include <QScreen>
#include <QTemporaryDir>
#include <QTimer>
#include <QVBoxLayout>
#include <QLabel>
#include <QDebug>
#include <atomic>
#include <condition_variable>
#include <deque>
#include <mutex>
#include <thread>
#include <utility>

namespace niricapture::ui {

QRect scrollControlsPlacement(const QRect &capture, const QList<QRect> &screens,
                              const QSize &controls) {
  if (!capture.isValid() || !controls.isValid())
    return {};
  for (const auto &screen : screens)
    if (screen.contains(capture))
      return QRect(screen.right() - controls.width() -
                       thumbnail::kThumbnailScreenMargin + 1,
                   screen.bottom() - controls.height() -
                       thumbnail::kThumbnailScreenMargin + 1,
                   controls.width(), controls.height());
  return {};
}

struct ScrollCaptureController::NiriState {
  QTimer *poll = nullptr;
  std::jthread worker;
  std::mutex mutex;
  std::condition_variable_any ready;
  std::deque<QImage> frames;
  ScrollStitcher stitcher;
  QImage lastFrame;
  QElapsedTimer sinceChange;
  QElapsedTimer sinceBegin;
  bool finalize = false;
  bool stop = false;
  bool changed = false;
  std::atomic<bool> limit{false};
  bool workerFailed = false;
  QString error;
  int dropped = 0;
  std::atomic<int> failures{0};
};

ScrollCaptureController::ScrollCaptureController(QWidget *parent)
    : QWidget(parent), m_niri(std::make_unique<NiriState>()) {
  setObjectName("scrollCaptureBar");
  setAttribute(Qt::WA_TranslucentBackground);
  hide();

  auto *menu = new QWidget(this);
  menu->setObjectName("thumbnailMenu");
  auto *layout = new QVBoxLayout(menu);
  layout->setContentsMargins(6, 6, 6, 6);
  auto *label = new QLabel(tr("Scrolling capture"), menu);
  label->setWordWrap(true);
  layout->addWidget(label);
  auto *cancel = new QPushButton(tr("Cancel"), menu);
  layout->addWidget(cancel);

  m_niri->poll = new QTimer(this);
  m_niri->poll->setInterval(110);
  m_niri->poll->setTimerType(Qt::PreciseTimer);
  connect(m_niri->poll, &QTimer::timeout, this,
          [this] { pollFrame(); });
  connect(cancel, &QPushButton::clicked, this,
          &ScrollCaptureController::cancel);
}

ScrollCaptureController::~ScrollCaptureController() { stop(); }

void ScrollCaptureController::setEditor(AnnotationEditor *) {}

void ScrollCaptureController::setWindowBackgroundProvider(
    std::function<QImage(const QImage &, const QRect &)>) {}

bool ScrollCaptureController::prepare(const QRect &capture, QString &error,
                                      const QString &windowAddress) {
  if (!QGuiApplication::platformName().startsWith("wayland")) {
    error = tr("Scrolling capture requires a Wayland session");
    return false;
  }
  if (capture.width() < 64 || capture.height() < 96) {
    error = tr("Select a larger scrolling area");
    return false;
  }
  for (auto *screen : QGuiApplication::screens())
    if (screen && screen->geometry().contains(capture)) {
      m_screen = screen;
      break;
    }
  if (!m_screen) {
    error = tr("Select a scrolling area within one monitor");
    return false;
  }
  m_capture = capture;
  m_windowAddress = windowAddress;
  m_niri->stitcher = ScrollStitcher{};
  qInfo("niricapture-scroll: prepare capture=%d,%d %dx%d screen=%s", capture.x(),
        capture.y(), capture.width(), capture.height(),
        qPrintable(m_screen ? m_screen->name() : QStringLiteral("?")));
  return true;
}

void ScrollCaptureController::updateTarget(const QRect &capture) {
  if (m_active || !m_screen || !m_screen->geometry().contains(capture) ||
      capture.width() < 64 || capture.height() < 96)
    return;
  m_capture = capture;
}

void ScrollCaptureController::start() {
  m_active = false;
  m_done = false;
  m_finishing = false;
  m_stopping = false;
}

void ScrollCaptureController::scroll(const QPointF &, double delta, int, bool,
                                     bool) {
  qInfo("niricapture-scroll: scroll delta=%.2f active=%d", delta, m_active ? 1 : 0);
  if (m_done || m_finishing || delta == 0.0 || m_active)
    return;
  begin();
}

void ScrollCaptureController::begin() {
  if (m_active || m_done || !m_niri || m_capture.isEmpty())
    return;
  m_active = true;
  m_niri->changed = false;
  m_niri->limit = false;
  m_niri->failures = 0;
  m_niri->sinceBegin.start();

  if (auto *overlay = parentWidget()) {
    overlay->hide();
  }
  emit began();

  m_niri->worker = std::jthread([state = m_niri.get()](std::stop_token token) {
    while (!token.stop_requested()) {
      QImage frame;
      {
        std::unique_lock lock(state->mutex);
        state->ready.wait(lock, token, [state] {
          return state->stop || !state->frames.empty() || state->finalize;
        });
        if (token.stop_requested() || state->stop) return;
        if (state->frames.empty()) {
          if (state->finalize) return;
          continue;
        }
        frame = std::move(state->frames.front());
        state->frames.pop_front();
      }
      if (frame.isNull()) continue;
      const auto result = state->stitcher.append(frame);
      if (result.status == ScrollStitcher::Status::LimitReached)
        state->limit = true;
      if (result.status == ScrollStitcher::Status::SizeChanged)
        ++state->failures;
    }
  });

  // Let the compositor commit the hidden overlay before taking the base frame.
  QTimer::singleShot(90, this, [this] {
    if (!m_active || m_finishing)
      return;
    const auto frame = grabFrame();
    if (frame.isNull()) {
      fail(tr("Could not start scrolling capture"));
      return;
    }
    m_niri->lastFrame = frame;
    m_niri->sinceChange.start();
    m_niri->sinceBegin.start();
    enqueue(frame);
    m_niri->poll->start();
  });
}

void ScrollCaptureController::pollFrame() {
  if (!m_active || m_finishing || !m_niri)
    return;
  if (m_niri->limit) {
    finish();
    return;
  }
  if (m_niri->sinceBegin.elapsed() > 120000) {
    finish();
    return;
  }
  const auto frame = grabFrame();
  if (frame.isNull()) {
    if (++m_niri->failures > 20) fail(tr("Scrolling capture stopped responding"));
    return;
  }
  m_niri->failures = 0;
  if (!m_niri->lastFrame.isNull() && m_niri->lastFrame == frame) {
    if (m_niri->changed && m_niri->sinceChange.elapsed() >= 1800) finish();
    return;
  }
  m_niri->lastFrame = frame;
  m_niri->changed = true;
  m_niri->sinceChange.restart();
  enqueue(frame);
}

QImage ScrollCaptureController::grabFrame() {
  if (m_capture.isEmpty())
    return {};
  const QString grim = trustedSystemProgram(QStringLiteral("grim"));
  if (grim.isEmpty())
    return {};
  QProcess process;
  process.setProgram(grim);
  process.setProcessEnvironment(trustedProcessEnvironment());
  process.setArguments({QStringLiteral("-g"),
                        QStringLiteral("%1,%2 %3x%4")
                            .arg(m_capture.x())
                            .arg(m_capture.y())
                            .arg(m_capture.width())
                            .arg(m_capture.height()),
                        QStringLiteral("-t"), QStringLiteral("png"),
                        QStringLiteral("-")});
  process.start();
  if (!process.waitForStarted(500))
    return {};
  if (!process.waitForFinished(3000)) {
    process.kill();
    process.waitForFinished(500);
    return {};
  }
  if (process.exitStatus() != QProcess::NormalExit || process.exitCode() != 0)
    return {};
  QImage frame;
  if (!frame.loadFromData(process.readAllStandardOutput(), "PNG") ||
      frame.isNull())
    return {};
  return frame;
}

void ScrollCaptureController::enqueue(QImage frame) {
  if (!m_niri || frame.isNull())
    return;
  {
    std::lock_guard lock(m_niri->mutex);
    if (m_niri->frames.size() >= 12) {
      m_niri->frames.pop_front();
      ++m_niri->dropped;
    }
    m_niri->frames.push_back(std::move(frame));
  }
  m_niri->ready.notify_one();
}

void ScrollCaptureController::finish() {
  if (!m_active || m_finishing || m_done || !m_niri)
    return;
  m_finishing = true;
  m_niri->poll->stop();
  joinWorker(false);
  m_layout = m_niri->stitcher.layout();
  m_thumbnail = m_niri->stitcher.image();
  m_originalResult = {};
  m_originalFirstFrame = {};
  m_originalGeometry = {};
  m_active = false;
  m_done = true;
  restoreOverlay();
  if (m_thumbnail.isNull()) {
    emit failed(tr("Scrolling capture produced no image"));
    emit cancelled();
    return;
  }
  emit completed(m_thumbnail);
}

void ScrollCaptureController::cancel() {
  if (m_done)
    return;
  m_finishing = true;
  if (m_niri && m_niri->poll)
    m_niri->poll->stop();
  joinWorker(true);
  m_active = false;
  m_done = true;
  restoreOverlay();
  emit cancelled();
}

void ScrollCaptureController::stop() {
  if (!m_niri)
    return;
  if (m_niri->poll)
    m_niri->poll->stop();
  joinWorker(true);
  m_active = false;
  m_done = true;
}

void ScrollCaptureController::joinWorker(bool discard) {
  if (!m_niri || !m_niri->worker.joinable())
    return;
  {
    std::lock_guard lock(m_niri->mutex);
    m_niri->finalize = true;
    if (discard)
      m_niri->stop = true;
  }
  m_niri->ready.notify_all();
  m_niri->worker.join();
}

void ScrollCaptureController::fail(const QString &reason) {
  if (m_done)
    return;
  emit failed(reason);
  cancel();
}

void ScrollCaptureController::restoreOverlay() {
  if (auto *overlay = parentWidget()) {
    overlay->show();
    overlay->raise();
  }
}

QRect ScrollCaptureController::previewGeometry() const { return m_capture; }

void ScrollCaptureController::exclude(const QList<QRect> &) {}

void ScrollCaptureController::setStatus(const QString &) {}

void ScrollCaptureController::relayoutPreview() {}

void ScrollCaptureController::closeEvent(QCloseEvent *event) {
  QWidget::closeEvent(event);
  cancel();
}

bool ScrollCaptureController::eventFilter(QObject *, QEvent *) { return false; }

} // namespace niricapture::ui
