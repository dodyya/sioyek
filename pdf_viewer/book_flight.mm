#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <QuartzCore/QuartzCore.h>
#include "book_flight.h"
#include <QApplication>
#include <QWidget>
#include <QElapsedTimer>
#include <QEvent>
#include <QTransform>
#include <vector>
#include <QOpenGLWidget>
#include <QThread>
#include <QTimer>
#include <algorithm>
#include <cmath>

// qmake builds Sioyek's Objective-C++ files without ARC.
@interface SioyekBookTile : NSView
@property(nonatomic,retain) NSImage *art;
@end
@implementation SioyekBookTile
- (void)drawRect:(NSRect)rect {
    [[NSColor clearColor] setFill];
    NSRectFillUsingOperation(self.bounds, NSCompositingOperationCopy);
    [self.art drawInRect:self.bounds];
}
- (void)dealloc { [_art release]; [super dealloc]; }
@end

namespace BookFlight {
namespace {
const Artwork& art() { static const Artwork a; return a; }
void setDock(bool away) {
    NSDockTile *dock=NSApp.dockTile;
    if (!dock) return;
    if (!away) {
        if ([dock.contentView isKindOfClass:SioyekBookTile.class]) {
            dock.contentView=nil;
            [dock display];
        }
        return;
    }
    if ([dock.contentView isKindOfClass:SioyekBookTile.class]) return;
    auto size=dock.size;
    SioyekBookTile *tile=[[SioyekBookTile alloc] initWithFrame:NSMakeRect(0,0,size.width,size.height)];
    static NSImage *recess=nil;
    if(!recess){
        CGImageRef img=art().icon(512,true).toCGImage();
        recess=[[NSImage alloc] initWithCGImage:img size:size];
        CGImageRelease(img);
    }
    tile.art=recess;
    dock.contentView=tile;
    [tile release];
    [dock display];
}

id attribute(id element,CFStringRef name) {
    CFTypeRef value=nullptr;
    if(element) AXUIElementCopyAttributeValue((AXUIElementRef)element,name,&value);
    return [(id)value autorelease];
}
// Ask only for the Dock's geometry, never request new permissions.
NSRect exactDockRect() {
    if(!AXIsProcessTrusted())return NSZeroRect;
    auto dock=[NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"].firstObject;
    if(!dock)return NSZeroRect;
    id app=[(id)AXUIElementCreateApplication(dock.processIdentifier) autorelease];
    AXUIElementSetMessagingTimeout((AXUIElementRef)app,.045);
    NSString *name=NSBundle.mainBundle.bundleURL.lastPathComponent.stringByDeletingPathExtension;
    for(id list in attribute(app,kAXChildrenAttribute)){
        for(id item in attribute(list,kAXChildrenAttribute)){
            NSString *title=attribute(item,kAXTitleAttribute);
            if(![title isEqualToString:name] && ![title.lowercaseString isEqualToString:@"sioyek"])continue;
            auto pos=(AXValueRef)attribute(item,kAXPositionAttribute);
            auto size=(AXValueRef)attribute(item,kAXSizeAttribute);
            CGPoint pt;CGSize sz;
            if(pos&&size&&AXValueGetValue(pos,kAXValueTypeCGPoint,&pt)&&
               AXValueGetValue(size,kAXValueTypeCGSize,&sz)&&sz.width>4&&sz.height>4){
                double side=std::min(sz.width,sz.height);
                return NSMakeRect(pt.x+(sz.width-side)*.5,
                    NSMaxY(NSScreen.screens.firstObject.frame)-pt.y-(sz.height+side)*.5,side,side);
            }
        }
    }
    return NSZeroRect;
}

NSRect dockRect(NSScreen *screen,NSRect last,bool entering) {
    NSRect exact=exactDockRect();
    if(!NSIsEmptyRect(exact))return exact;
    if(!entering&&!NSIsEmptyRect(last)) {
        for(NSScreen *candidate in NSScreen.screens)if(NSIntersectsRect(last,candidate.frame))return last;
    }
    NSDictionary *prefs=[NSUserDefaults.standardUserDefaults persistentDomainForName:@"com.apple.dock"];
    NSString *side=prefs[@"orientation"];
    NSPoint mouse=NSEvent.mouseLocation;
    for(NSScreen *candidate in NSScreen.screens) {
        if(NSPointInRect(mouse,candidate.frame)&&!NSPointInRect(mouse,candidate.visibleFrame)
           && mouse.y<NSMaxY(candidate.visibleFrame))screen=candidate;
    }
    NSRect f=screen.frame, v=screen.visibleFrame;
    double left=NSMinX(v)-NSMinX(f),right=NSMaxX(f)-NSMaxX(v),bottom=NSMinY(v)-NSMinY(f);
    bool onLeft=left>20||[side isEqual:@"left"],onRight=right>20||[side isEqual:@"right"];
    bool vertical=onLeft||onRight;
    double extent=vertical?f.size.height:f.size.width;
    double thickness=onLeft?left:(onRight?right:bottom);
    double tile=[prefs[@"tilesize"] doubleValue];
    if(tile<16)tile=56;
    if(thickness>24)tile=std::min(tile,thickness-10);
    // A Dock launch supplies a useful pointer even without Accessibility.
    double edge=onLeft?mouse.x-NSMinX(f):(onRight?NSMaxX(f)-mouse.x:mouse.y-NSMinY(f));
    double center;
    if(entering&&NSPointInRect(mouse,f)&&edge>=0&&edge<tile+15) {
        center=vertical?NSMaxY(f)-mouse.y:mouse.x-NSMinX(f);
    } else {
        NSArray *apps=prefs[@"persistent-apps"];
        NSInteger index=1;
        for(NSDictionary *entry in apps){
            NSDictionary *data=entry[@"tile-data"];
            if([data[@"bundle-identifier"] isEqual:@"info.sioyek.sioyek"]||
               [[data[@"file-label"] lowercaseString] isEqual:@"sioyek"])break;
            ++index;
        }
        NSInteger count=apps.count+[prefs[@"persistent-others"] count]+[prefs[@"recent-apps"] count]+3;
        double pitch=std::min(tile+4,(extent-28)/count);
        tile=std::min(tile,pitch);
        center=apps.count?extent*.5+(index+.5-count*.5)*pitch:extent*.5;
    }
    double inset=std::max(tile*.5+6,thickness*.55);
    NSPoint c=vertical?NSMakePoint(onLeft?NSMinX(f)+inset:NSMaxX(f)-inset,NSMaxY(f)-center):
                       NSMakePoint(NSMinX(f)+center,NSMinY(f)+inset);
    return NSMakeRect(c.x-tile*.5,c.y-tile*.5,tile,tile);
}

// All coordinates here are in a 440 point local book canvas. A single
// shared time origin keeps masks, gradients and the PDF in lockstep.
constexpr double mid=220.;
constexpr CGRect canvas={{0,0},{440,440}};
static CGPoint localPoint(double x,double y){return CGPointMake(mid+x,mid-y);}
static id pathFor(const QPainterPath& path,int side=1) {
    CGMutablePathRef result=CGPathCreateMutable();
    auto point=[&](int i){
        auto e=path.elementAt(i);
        return localPoint(e.x*side,e.y);
    };
    for(int i=0;i<path.elementCount();++i){
        auto v=point(i);
        switch(path.elementAt(i).type){
        case QPainterPath::MoveToElement:CGPathMoveToPoint(result,nullptr,v.x,v.y); break;
        case QPainterPath::LineToElement:CGPathAddLineToPoint(result,nullptr,v.x,v.y);break;
        case QPainterPath::CurveToElement:{
            auto b=point(i+1),c=point(i+2);
            CGPathAddCurveToPoint(result,nullptr,v.x,v.y,b.x,b.y,c.x,c.y);i+=2;break;
        }
        default:break;
        }
    }
    CGPathCloseSubpath(result);
    return (id)CFAutorelease(result);
}
static id rgb(int value) {
    return (id)[NSColor colorWithSRGBRed:(value>>16)/255. green:((value>>8)&255)/255.
                                  blue:(value&255)/255. alpha:1].CGColor;
}
struct LeafLayers {
    CALayer *group=nil;
    CAShapeLayer *clip=nil;
    CAGradientLayer *violet=nil,*paper=nil;
    void make(CALayer *parent,int side,bool raised) {
        group=[CALayer layer];group.frame=canvas;
        [parent addSublayer:group];
        clip=[CAShapeLayer layer];clip.frame=canvas;
        group.mask=clip;
        violet=[CAGradientLayer layer];paper=[CAGradientLayer layer];
        violet.colors=raised?@[rgb(0x6632bc),rgb(0xaa78fc),rgb(0xe1cbff),rgb(0xc3a1fa)]:
            side<0?@[rgb(0x5218a4),rgb(0x8046d1),rgb(0xb28af9),rgb(0x9969f1)]:
                   @[rgb(0x451694),rgb(0x6921bd),rgb(0x8042e8),rgb(0x9959fc)];
        paper.colors=raised?@[rgb(0xd6cae9),rgb(0xf7f2ff),rgb(0xe7e0f2),rgb(0xfffdfa)]:
                            @[rgb(0xcac2db),rgb(0xf4f0fa),rgb(0xfffefc),rgb(0xfbf9f6)];
        for(CAGradientLayer *layer in @[violet,paper]){
            layer.locations=raised?@[@0,@.24,@.83,@1]:@[@0,@.19,@.67,@1];
            layer.frame=canvas;
            layer.startPoint=CGPointMake(.5,.5);
            layer.endPoint=CGPointMake(.5+side*168./440,.5);
            [group addSublayer:layer];
        }
        if(!raised){
            auto gloss=[CAGradientLayer layer];gloss.frame=canvas;
            gloss.colors=@[(id)[NSColor colorWithWhite:1 alpha:.35].CGColor,
                           (id)[NSColor colorWithWhite:1 alpha:0].CGColor,
                           (id)[NSColor colorWithSRGBRed:.28 green:.02 blue:.66 alpha:.27].CGColor];
            gloss.startPoint=CGPointMake(.5,.83);gloss.endPoint=CGPointMake(.5,.24);
            [group insertSublayer:gloss below:paper];
        }
    }
};

struct Scene {
    CALayer *book=nil,*document=nil,*gutter=nil,*shadow=nil;
    LeafLayers left,right,moving;
    double height=0;
    void setup(CALayer *root,double panelHeight) {
        height=panelHeight;
        book=[CALayer layer];book.bounds=canvas;
        [root addSublayer:book];
        shadow=[CALayer layer];shadow.frame=canvas;
        shadow.shadowColor=(CGColorRef)rgb(0x3d167b);
        shadow.shadowOffset=CGSizeMake(0,-9);shadow.shadowRadius=10;
        shadow.shadowOpacity=.32;
        [book addSublayer:shadow];
        left.make(book,-1,false);right.make(book,1,false);
        document=[CALayer layer];
        document.anchorPoint=CGPointZero;document.position=CGPointMake(mid,mid);
        document.bounds=CGRectMake(0,0,168,238);
        document.backgroundColor=NSColor.whiteColor.CGColor;
        document.masksToBounds=YES;
        [book addSublayer:document];
        auto shade=[CAGradientLayer layer];shade.frame=CGRectMake(0,0,42,238);
        shade.colors=@[(id)[NSColor colorWithSRGBRed:.15 green:.05 blue:.26 alpha:.32].CGColor,
                       (id)[NSColor colorWithWhite:.2 alpha:.05].CGColor,(id)NSColor.clearColor.CGColor];
        shade.startPoint=CGPointMake(0,.5);shade.endPoint=CGPointMake(1,.5);
        [document addSublayer:shade];gutter=shade;
        moving.make(book,1,true);
    }
    static CATransform3D projection(const QPolygonF& quad) {
        // The hinge and outer edge are parallel and equal in length.
        // Express the page in its bottom-left basis, with y increasing up.
        const auto x=(quad[2]-quad[3])/168.;
        const auto y=(quad[0]-quad[3])/238.;
        return CATransform3DMakeAffineTransform(CGAffineTransformMake(
            x.x(),-x.y(),y.x(),-y.y(),quad[3].x(),-quad[3].y()));
    }
    // Sample only geometry, never bitmaps. Core Animation interpolates
    // the tracks on the display's own clock. Reversal reuses these layers.
    void play(QRectF from,QRectF to,double start,double end,double seconds) {
        @autoreleasepool {
            const int samples=std::max(2,int(std::ceil(36*std::abs(end-start))));
            std::vector<Pose> poses;
            poses.reserve(samples+1);
            for(int i=0;i<=samples;i++)poses.emplace_back(from,to,start+(end-start)*i/samples);
            [CATransaction begin];[CATransaction setDisableActions:YES];
            auto track=[&](CALayer *layer,NSString *key,auto value){
                auto values=[NSMutableArray arrayWithCapacity:samples+1];
                for(const auto& pose:poses)[values addObject:value(pose)];
                CAKeyframeAnimation *a=[CAKeyframeAnimation animationWithKeyPath:key];
                a.values=values;a.duration=seconds;
                a.fillMode=kCAFillModeBoth;a.removedOnCompletion=NO;
                [layer addAnimation:a forKey:key];
            };
            track(book,@"position",[&](const Pose& p){
                return [NSValue valueWithPoint:NSMakePoint(p.center.x(),height-p.center.y())];
            });
            track(book,@"transform",[](const Pose& p){
                auto tr=CATransform3DMakeScale(p.unit,p.unit,1);
                return [NSValue valueWithCATransform3D:CATransform3DRotate(tr,-p.radians,0,0,1)];
            });
            track(shadow,@"shadowPath",[](const Pose& p){
                auto both=p.page;both.addPath(QTransform::fromScale(-1,1).map(p.page));
                return pathFor(both);
            });
            auto fading=[](const Pose& p){return @(p.fade);};
            track(shadow,@"opacity",fading);
            for(auto *layer:{&left,&right,&moving}){
                track(layer->paper,@"opacity",[](const Pose& p){return @(p.paper);});
                if(layer==&moving)continue;
                track(layer->group,@"opacity",fading);
                track(layer->clip,@"path",[&](const Pose& p){return pathFor(p.page,layer==&left?-1:1);});
            }
            track(moving.clip,@"path",[](const Pose& p){return pathFor(p.sheet);});
            track(moving.group,@"opacity",[](const Pose& p){return @(p.turn);});
            for(CAGradientLayer *layer in @[moving.violet,moving.paper]){
                track(layer,@"endPoint",[](const Pose& p){
                    return [NSValue valueWithPoint:NSMakePoint(.5+p.edge/440.,.5+.04*(1-p.paper))];
                });
            }
            track(document,@"transform",[](const Pose& p){
                return [NSValue valueWithCATransform3D:projection(p.document)];
            });
            track(document,@"opacity",[](const Pose& p){return @(p.reveal);});
            track(document,@"cornerRadius",[](const Pose& p){return @(2.5*p.zoom);});
            track(gutter,@"opacity",fading);
            [CATransaction commit];
        }
    }
};

class Flight final: public QObject {
    QWidget *w;
    QTimer finish, grab;
    Scene scene;
    QElapsedTimer elapsed;
    NSPanel *panel=nil;
    NSRect anchor=NSZeroRect;
    QRectF origin, destination;
    double alpha=1, phase=0;
    bool opened=false, leaving=false, captured=false;
    static constexpr double duration=790.;
    NSWindow *native() const {return [(NSView*)w->winId() window];}
    bool enabled() const {
        return NSApp && NSScreen.screens.count>0 &&
            !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion &&
            !qEnvironmentVariableIsSet("SIOYEK_NO_BOOK_FLIGHT");
    }
    void capture(){
        // Qt owns the drawable. This does not require Screen Recording access.
        QImage im;
        for(auto *view:w->findChildren<QOpenGLWidget*>()) {
            if(view->isVisibleTo(w)&&view->width()>.75*w->width()&&view->isValid()) {
                im=view->grabFramebuffer();
                if(!im.isNull())break;
            }
        }
        if(im.isNull())im=w->grab().toImage();
        im.setDevicePixelRatio(1);
        if(im.width()>1900||im.height()>1900) im=im.scaled(1900,1900,Qt::KeepAspectRatio,Qt::FastTransformation);
        CGImageRef image=im.toCGImage();
        if(!image)return;
        [CATransaction begin];[CATransaction setDisableActions:YES];
        scene.document.contents=(id)image;
        [CATransaction commit];
        CGImageRelease(image);
        captured=true;
    }
    bool prepare(bool entering){
        NSWindow *window=native();
        NSScreen *screen=window.screen?:NSScreen.mainScreen;
        if(!window||!screen||NSIsEmptyRect(window.frame))return false;
        anchor=dockRect(screen,anchor,entering);
        NSRect target=[window contentRectForFrameRect:window.frame];
        NSRect bounds=NSInsetRect(NSUnionRect(anchor,target),-160,-160);
        bounds=NSIntegralRect(bounds);
        auto local=[&](NSRect r){
            return QRectF(NSMinX(r)-NSMinX(bounds),NSMaxY(bounds)-NSMaxY(r),r.size.width,r.size.height);
        };
        destination=local(target);origin=local(anchor);
        panel=[[NSPanel alloc] initWithContentRect:bounds
            styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel
            backing:NSBackingStoreBuffered defer:NO];
        if(!panel)return false;
        panel.releasedWhenClosed=NO;panel.opaque=NO;panel.backgroundColor=NSColor.clearColor;
        panel.hasShadow=NO;panel.ignoresMouseEvents=YES;panel.hidesOnDeactivate=NO;
        panel.animationBehavior=NSWindowAnimationBehaviorNone;
        panel.level=CGWindowLevelForKey(kCGDockWindowLevelKey)+1;
        panel.collectionBehavior=NSWindowCollectionBehaviorTransient|
            NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorIgnoresCycle;
        panel.contentView.layer=[CALayer layer];panel.contentView.wantsLayer=YES;
        panel.contentView.layer.masksToBounds=NO;
        [CATransaction begin];[CATransaction setDisableActions:YES];
        scene.setup(panel.contentView.layer,bounds.size.height);
        [CATransaction commit];
        return true;
    }
    void clear(){
        finish.stop();grab.stop();
        if(panel){[panel orderOut:nil];[panel release];panel=nil;}
        scene=Scene{};
        captured=false;
    }
    // Closing a window destroys state. A Dock return only parks the app.
    // Keep a signed flight direction so another click can reverse in place.
    bool returning=false;
    double startPhase=0;
    static Flight*& parked() {
        static Flight *value=nullptr;
        return value;
    }
    static QElapsedTimer& unhidden() {
        static QElapsedTimer stamp;
        return stamp;
    }
    double currentPhase() const {
        return std::clamp(startPhase+elapsed.elapsed()*(returning?-1./530.:1./duration),0.,1.);
    }
    void run(bool back) {
        if(finish.isActive())phase=currentPhase();
        finish.stop();grab.stop();
        returning=back;
        startPhase=phase;
        const double ms=std::max(1.,back?phase*530.:(1.-phase)*duration);
        scene.play(origin,destination,phase,back?0.:1.,ms/1000.);
        [panel orderFrontRegardless];
        [CATransaction flush];
        elapsed.start();
        if(!back&&!captured)grab.start(std::max(0,int((.24-phase)*duration)));
        finish.start(int(std::ceil(ms)));
    }
    void park() {
        clear();
        returning=false;
        phase=0;
        parked()=this;
        setDock(false);
        [NSApp hide:nil];
        // AppKit may queue hide until after this run-loop iteration.
        // Recover if a system transition prevents it from completing.
        QTimer::singleShot(400,this,[this]{
            if(parked()!=this)return;
            w->setWindowOpacity(alpha);
            if(!NSApp.hidden){
                parked()=nullptr;
                if(enabled())setDock(true);
            }
        });
    }
    void toggle() {
        if(finish.isActive()){
            run(!returning);
            return;
        }
        alpha=w->windowOpacity();
        if(!enabled()||!prepare(true)){park();return;}
        capture();
        phase=1;
        w->setWindowOpacity(0);
        run(true);
    }
    void restore() {
        parked()=nullptr;
        if(leaving||!w->isVisible()||w->isMinimized()||!enabled()){
            w->setWindowOpacity(alpha);
            return;
        }
        w->setWindowOpacity(0);
        if(!prepare(true)){
            w->setWindowOpacity(alpha);
            return;
        }
        setDock(true);
        phase=0;
        run(false);
    }
    void complete(){
        phase=returning?0.:1.;
        if(returning&&w->isVisible()&&!w->isMinimized()&&!NSApp.hidden){park();return;}
        w->setWindowOpacity(alpha);
        clear();
    }
    bool eventFilter(QObject* object,QEvent* event) override {
        if(object==w&&event->type()==QEvent::Show&&!opened&&!event->spontaneous()){
            opened=true;
            if(!enabled()||w->isMinimized())return false;
            alpha=w->windowOpacity();
            w->setWindowOpacity(0);
            // Defer until Qt has restored the document geometry.
            QTimer::singleShot(0,this,[this]{
                if(leaving||!w->isVisible()||!prepare(true)){w->setWindowOpacity(alpha);return;}
                setDock(true);run(false);
            });
        }
        return false;
    }
public:
    static void handleReopen() {
        if(NSApp.hidden){[NSApp unhide:nil];return;}
        // AppKit can unhide before dispatching the same click's reopen event.
        if(parked())return;
        if(unhidden().isValid()&&unhidden().elapsed()<150)return;
        if(NSApp.modalWindow||QApplication::activeModalWidget()||NSApp.keyWindow.attachedSheet)return;
        Flight *front=nullptr,*mini=nullptr;
        NSArray *ordered=NSApp.orderedWindows;
        NSUInteger rank=NSNotFound;
        for(auto *widget:QApplication::topLevelWidgets()){
            if(!widget->isVisible()||!widget->inherits("MainWidget"))continue;
            for(auto *child:widget->children()){
                auto *f=dynamic_cast<Flight*>(child);
                if(!f||f->leaving||!f->opened)continue;
                if(widget->isMinimized()){mini=f;continue;}
                NSUInteger pos=[ordered indexOfObject:f->native()];
                if(!front||pos<rank){front=f;rank=pos;}
            }
        }
        if(front) {
            NSWindow *window=front->native();
            if(window.attachedSheet)return;
            if(!window.onActiveSpace){[window makeKeyAndOrderFront:nil];return;}
            front->toggle();
        } else if(mini) {
            [mini->native() deminiaturize:nil];
        }
    }
    static void willUnhide() {
        if(auto *f=parked();f&&f->enabled())f->w->setWindowOpacity(0);
    }
    static void didUnhide() {
        unhidden().start();
        if(auto *f=parked()) f->restore();
    }
    Flight(QWidget* widget):QObject(widget),w(widget){
        w->installEventFilter(this);
        finish.setSingleShot(true);
        finish.setTimerType(Qt::PreciseTimer);
        grab.setSingleShot(true);
        connect(&finish,&QTimer::timeout,this,[this]{complete();});
        connect(&grab,&QTimer::timeout,this,[this]{
            if(panel&&!captured&&w->isVisible()&&!w->isMinimized()&&!NSApp.hidden)capture();
        });
        connect(qApp,&QCoreApplication::aboutToQuit,this,[this]{closeBook();});
    }
    ~Flight()override {if(parked()==this)parked()=nullptr;clear();}
    void closeBook(){
        if(leaving||!opened||NSApp.hidden||parked()||!w->isVisible()||w->isMinimized()||!enabled())return;
        leaving=true;
        if(finish.isActive())phase=currentPhase();
        else {
            if(!prepare(false))return;
            capture();phase=1;
        }
        finish.stop();grab.stop();
        w->setWindowOpacity(0);
        // Sioyek can call exit(0) directly after persistence. On actual quit
        // only, let the compositor finish without re-entering the close handler.
        if(phase>.001){
            scene.play(origin,destination,phase,0.,.53*phase);
            [panel orderFrontRegardless];
            [CATransaction flush];
            QThread::msleep(static_cast<unsigned long>(std::ceil(530.*phase)));
        }
        clear();
        bool others=false;
        for(auto other:QApplication::topLevelWidgets())
            if(other!=w&&other->isVisible()&&other->inherits("MainWidget"))others=true;
        if(!others)setDock(false);
    }
};
}
}

// Listen only for the native reopen event. Qt keeps its application delegate
// and continues to own document-open, activation and termination events.
@interface SioyekBookReopen : NSObject
@end
@implementation SioyekBookReopen
- (void)install:(NSNotification *)note {
    [NSAppleEventManager.sharedAppleEventManager setEventHandler:self
        andSelector:@selector(reopen:reply:) forEventClass:kCoreEventClass andEventID:kAEReopenApplication];
}
- (void)reopen:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply {
    BookFlight::Flight::handleReopen();
}
- (void)willUnhide:(NSNotification *)note { BookFlight::Flight::willUnhide(); }
- (void)didUnhide:(NSNotification *)note { BookFlight::Flight::didUnhide(); }
@end

namespace BookFlight {
void attach(QWidget *w){
    static SioyekBookReopen *listener=nil;
    if(!listener){
        listener=[SioyekBookReopen new];
        NSNotificationCenter *nc=NSNotificationCenter.defaultCenter;
        // AppKit installs its own reopen handler during launch.
        [nc addObserver:listener selector:@selector(install:) name:NSApplicationDidFinishLaunchingNotification object:NSApp];
        QTimer::singleShot(0,qApp,[]{[listener install:nil];});
        [nc addObserver:listener selector:@selector(willUnhide:) name:NSApplicationWillUnhideNotification object:NSApp];
        [nc addObserver:listener selector:@selector(didUnhide:) name:NSApplicationDidUnhideNotification object:NSApp];
    }
    new Flight(w);
}

void depart(QWidget *w){
    for(auto *child:w->children()) if(auto *flight=dynamic_cast<Flight*>(child)){
        flight->closeBook();return;
    }
}
}
