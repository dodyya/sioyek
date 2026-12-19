#pragma once
#include <QImage>
#include <QPainterPath>
#include <QRectF>

class QWidget;

namespace BookFlight {
// Geometry samples for the Core Animation tracks, in top-left coordinates.
struct Pose {
    QPointF center;
    double unit, radians, paper, fade, zoom, reveal, turn, edge;
    QPainterPath page, sheet;
    QPolygonF document;
    Pose(QRectF origin, QRectF destination, double t);
};
struct Artwork {
    Artwork();
    QImage icon(int pixels, bool away) const;
};
void attach(QWidget*);
void depart(QWidget*);
}
