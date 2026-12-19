#pragma once
#include <QTimer>
#include <functional>

class Document;

// A timeout requests a paint. It does not mean the visible textures are ready.
class ZoomState {
    QTimer settle;
    Document* document = nullptr;
    float zoom = 0;
    bool exact_pass = false;
    bool missing = false;

public:
    explicit ZoomState(std::function<void()> repaint) {
        settle.setSingleShot(true);
        settle.setTimerType(Qt::PreciseTimer);
        settle.setInterval(85);
        QObject::connect(&settle, &QTimer::timeout, &settle, [this, repaint] {
            exact_pass = true;
            repaint();
        });
    }

    void begin_frame(Document* current, float scale) {
        if (document != current) {
            document = current;
            exact_pass = false;
            settle.stop();
        } else if (zoom != scale) {
            exact_pass = false;
            settle.start();
        }
        zoom = scale;
        missing = false;
    }

    bool preview() const { return settle.isActive(); }
    bool waiting_for_textures() const { return exact_pass; }
    void require_texture(bool exact) { missing |= !exact; }
    void end_frame() { if (!missing) exact_pass = false; }

    bool pending(Document* current, float scale) const {
        return document == current && (zoom != scale || preview() || exact_pass);
    }
};
