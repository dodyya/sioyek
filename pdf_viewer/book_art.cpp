#include "book_flight.h"
#include <QPainter>
#include <QPainterPath>
#include <algorithm>
#include <cmath>

namespace BookFlight {
namespace {
using Point = QPointF;
using Rect = QRectF;
constexpr double pi = 3.141592653589793;
double ease(double a, double b, double x) {
    double v = std::clamp((x-a)/(b-a),0.,1.);
    return v*v*(3-2*v);
}
double mix(double a, double b, double t) {return a+(b-a)*t;}
QLinearGradient gradient(Point a, Point b, std::initializer_list<QColor> colors) {
    QLinearGradient g(a,b); int i=0;
    for(auto c:colors) g.setColorAt(double(i++)/(colors.size()-1),c);
    return g;
}
// Leave the standard macOS icon margin.
constexpr double dockSpan = 208./256.;
QPainterPath silhouette() {
    constexpr double k=168, j=168;
    QPainterPath shape;
    shape.moveTo(k,0);shape.lineTo(512-j,0);
    shape.cubicTo(512-.25*j,0,512,.25*j,512,j);
    shape.lineTo(512,512-j);
    shape.cubicTo(512,512-.25*j,512-.25*j,512,512-j,512);
    shape.lineTo(k,512);
    shape.cubicTo(.25*k,512,0,512-.25*k,0,512-k);
    shape.lineTo(0,k);shape.cubicTo(0,.25*k,.25*k,0,k,0);
    shape.closeSubpath();
    return shape;
}
void stroke(QPainter& p,const QPainterPath& path,QBrush color,double width) {
    p.strokePath(path,QPen(color,width,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
}

QColor blend(QColor a,QColor b,double t) {
    return QColor::fromRgbF(mix(a.redF(),b.redF(),t),mix(a.greenF(),b.greenF(),t),
                            mix(a.blueF(),b.blueF(),t),mix(a.alphaF(),b.alphaF(),t));
}
void light(QPainter& p,Point at,double radius,QColor c) {
    QRadialGradient g(at,radius);
    g.setColorAt(0,c);c.setAlpha(0);g.setColorAt(1,c);
    p.fillRect(Rect(at-Point(radius,radius),QSizeF(2*radius,2*radius)),g);
}
struct Spread {
    double w, half, rise, flare;
    Point corner(int side,int bottom) const {
        return {side*w,(bottom?half:-half)-rise+(bottom?flare:-flare)};
    }
    QPolygonF face(int side) const {
        return {{0,-half},corner(side,0),corner(side,1),{0,half}};
    }
};

void ground(QPainter& p,bool away) {
    const auto tile=silhouette();
    p.save();
    p.setClipPath(tile,Qt::IntersectClip);
    p.fillRect(Rect(0,0,512,512),gradient({240,0},{266,518},
        {"#fdfcff","#f5f3fd","#e4e0f3"}));
    light(p,{84,116},323,QColor(255,255,255,223));
    light(p,{423,366},247,QColor(195,176,249,72));
    stroke(p,tile,gradient({100,0},{220,512},
        {QColor(250,248,255,200),QColor(255,255,255,188),QColor(139,123,171,104)}),7);
    if(away) p.fillRect(Rect(0,0,512,512),QColor(173,151,219,22));
    p.restore();
}

// Each page starts with an arch across the top and bottom. The arch
// relaxes as the book opens so the PDF can lie flat against the right side.
QPainterPath leaf(const Spread& b,double k,bool lifted) {
    auto xy=[&](double x,double y) {
        const double u=x/168.;
        const double baseline=y>0?b.half:-b.half;
        const double fall=b.rise+(y>0?-b.flare:b.flare);
        return Point(x,mix(y,baseline-u*fall,k));
    };
    QPainterPath page;
    page.moveTo(0,-b.half);
    if(lifted) {
        page.cubicTo(xy(20,-139),xy(55,-170),xy(109,-187));
        page.cubicTo(xy(119,-190),xy(125,-185),xy(125,-175));
        page.lineTo(125,mix(30.,b.half-(b.rise-b.flare)*.744,k));
        page.cubicTo(xy(125,40),xy(120,46),xy(111,49));
        page.cubicTo(xy(69,60),xy(28,81),Point(0,b.half));
    } else {
        page.cubicTo(xy(29,-132),xy(88,-147),xy(151,-138));
        page.cubicTo(xy(163,-136),xy(168,-130),xy(168,-118));
        page.lineTo(b.corner(1,1)-Point(0,19*(1-k)));
        page.cubicTo(xy(168,69),xy(162,75),xy(151,74));
        page.cubicTo(xy(87,67),xy(39,80),{0,b.half});
    }
    page.closeSubpath();
    return page;
}
void shade(QPainter& p,const QPainterPath& path,double amount,int samples) {
    p.save();
    p.setOpacity(p.opacity()*amount);
    for(int j=1;j<=samples;++j){
        double i=14.*j/samples;
        auto a=path.translated(0,3+i*.9);
        p.fillPath(a,QColor(53,15,112,84/samples));
        stroke(p,a,QColor(60,14,124,int(7*(24-i*4/3)/samples)),i*3);
    }
    p.restore();
}
void spread(QPainter& p,const Spread& b,double k,bool inset) {
    const auto right=leaf(b,k,false),left=QTransform::fromScale(-1,1).map(right);
    const auto both=right.united(left);
    if(inset) {
        auto well=both.united(leaf(b,0,true));
        p.fillPath(well.translated(0,4),Qt::white);
        p.fillPath(well,gradient({0,-145},{0,116},{"#b9abd9","#dbd3ed"}));
        p.save();p.setClipPath(well);
        for(int i=1;i<=14;++i)stroke(p,well.translated(0,5),QColor(68,36,128,17-i),i*2.6);
        p.restore();
        return;
    }
    shade(p,both,1.,k==0?28:6);
    p.fillPath(both.translated(0,4),QColor("#6036b4"));
    p.fillPath(both,blend("#572ca5","#e0d8ec",k));
    for(int side:{-1,1}) {
        const auto& path=side>0?right:left;
        QLinearGradient g(0,0,side*168,0);
        g.setColorAt(0,blend(side<0?"#4c159e":"#451694","#cac2db",k));
        g.setColorAt(.19,blend(side<0?"#7941ca":"#6921bd","#f4f0fa",k));
        g.setColorAt(.67,blend(side<0?"#b68afa":"#8042e8","#fffefc",k));
        g.setColorAt(1,blend(side<0?"#9969f1":"#9959fc","#fbf9f6",k));
        p.fillPath(path,g);
        p.save();p.setClipPath(path,Qt::IntersectClip);
        p.fillRect(Rect(-190,-180,380,360),gradient({0,-146},{0,112},
            {QColor(255,245,255,int(110*(1-k))),QColor(255,255,255,0),QColor(71,6,167,int(93*(1-k)))}));
        stroke(p,path,gradient({0,-150},{0,110},{QColor(255,255,255,175),QColor(230,222,255,28),QColor(73,17,143,90)}),3);
        p.restore();
    }
}
// The raised page is already partway through its turn in the Dock.
// Interpolate the Bezier controls into the perspective of the moving page.
QPainterPath turningPage(const Spread& book,double t,double& edgeX) {
    const double a=ease(.22,.69,t);

    const double theta=mix(.222,1.,a)*pi;
    const double open=ease(.04,.39,t);
    const double s=sin(theta);
    auto edge=[&](double u,double v){
        double z=s*(u+.13*sin(pi*u));
        double f=1/(1-.195*z);
        double x=book.w*(cos(theta)*u+.19*s*std::abs(cos(theta))*sin(pi*u));
        double y=(v*2-1)*(book.half+book.flare*u)-book.rise*u-.09*book.w*z;
        return Point(x*f,y*f);
    };
    auto sheet=leaf(Spread{168,108,33,0},0,true);
    if(t>0) {
        const auto start=sheet;
        sheet=QPainterPath();
        auto control=[&](int index,double u,double v){
            auto el=start.elementAt(index);
            Point from(el.x,el.y);
            return from*(1-open)+edge(u,v)*open;
        };
        sheet.moveTo(0,-book.half);
        sheet.cubicTo(control(1,.18,0),control(2,.41,0),control(3,.86,0));
        sheet.cubicTo(control(4,.98,0),control(5,1,0),control(6,1,.066));
        sheet.lineTo(control(7,1,.91));
        sheet.cubicTo(control(8,1,1),control(9,.96,1),control(10,.875,1));
        sheet.cubicTo(control(11,.61,1),control(12,.24,1),Point(0,book.half));
        sheet.closeSubpath();
    }
    edgeX=mix(125.,edge(1,.5).x(),open);
    return sheet;
}
void flyleaf(QPainter& p,const Spread& book) {
    auto sheet=leaf(book,0,true);
    p.save();p.setClipPath(leaf(book,0,false),Qt::IntersectClip);
    shade(p,sheet,.8,28);p.restore();
    constexpr double to=125,open=0,k=0,s=0;
    QLinearGradient g(0,0,to,-18*(1-open));
    g.setColorAt(0,blend("#6632bc","#d6cae9",k));
    g.setColorAt(.24,blend("#a872f8","#f7f2ff",k));
    g.setColorAt(.83,blend("#d8baff",blend("#fffdf9","#d6cbe6",s*.68),k));
    g.setColorAt(1,blend("#b691fa","#fffdfa",k));
    p.fillPath(sheet,g);
    p.save();p.setClipPath(sheet,Qt::IntersectClip);
    p.fillRect(Rect(-220,-210,440,400),gradient({0,-175},{0,108},
            {QColor(255,248,255,int(96*(1-k))),QColor(255,255,255,0),QColor(98,28,221,int(125*(1-k)))}));
    stroke(p,sheet,gradient({0,-177},{0,96},{QColor(255,255,255,191),QColor(238,231,255,46)}),3*(1-k)+.15);
    p.restore();
}
void logo(QPainter& p,bool away) {
    ground(p,away);
    p.save();p.translate(256,286);
    Spread book{168,108,33,0};
    spread(p,book,0,away);
    if(!away)flyleaf(p,book);
    p.restore();
}
}
Artwork::Artwork()=default;
QImage Artwork::icon(int px,bool away) const {
    QImage im(px,px,QImage::Format_ARGB32_Premultiplied);
    im.fill(Qt::transparent);
    QPainter p(&im);
    p.setRenderHint(QPainter::Antialiasing);
    p.translate(px*24./256,px*24./256);
    p.scale(px*dockSpan/512.,px*dockSpan/512.);
    logo(p,away);
    return im;
}
Pose::Pose(Rect origin,Rect dest,double t) {
    const double lift=ease(0,.61,t);
    const double h=std::min({dest.height()*.71,dest.width()*.60,540.});
    zoom=ease(.62,1,t);
    paper=ease(.21,.525,t);
    unit=mix(origin.width()*dockSpan*168./512,h*.645,lift)/168.;
    Point start=origin.center(),end=dest.center();
    double arc=sin(lift*pi);
    center=start+(end-start)*lift+Point(arc*(start.x()<end.x()?30:-30),-arc*std::min(102.,dest.height()*.16));
    center.ry()+=unit*(30*(1-paper)+9*paper)*(1-zoom);
    radians=arc*(start.x()<end.x()?4:-4)*pi/180;
    Spread book{168,mix(108,119,paper),mix(33,14,paper)*(1-zoom),0};
    fade=1-ease(.675,.87,t);
    reveal=ease(.39,.55,t);
    turn=1-ease(.62,.69,t);
    page=leaf(book,paper,false);
    sheet=turningPage(book,t,edge);
    document=book.face(1);
    // Keep the target finite even for a small Dock origin.
    Rect target(-dest.width()*.5/unit,-dest.height()*.5/unit,dest.width()/unit,dest.height()/unit);
    QPolygonF dst{target.topLeft(),target.topRight(),target.bottomRight(),target.bottomLeft()};
    for(int i=0;i<4;++i)document[i]+=(dst[i]-document[i])*zoom;
}
}
