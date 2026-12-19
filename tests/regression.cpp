#include <QApplication>
#include <QElapsedTimer>
#include <QPdfWriter>
#include <QTemporaryDir>
#include <QThread>
#include <QDir>
#include <QFileInfo>
#include <sstream>
#include "checksum.h"
#include "database.h"
#include "document.h"
#include "document_view.h"
#include "pdf_renderer.h"
#include "pdf_view_opengl_widget.h"
#include "utils.h"

#define CHECK(x) do { if (!(x)) { std::cerr << "Failed at line " << __LINE__ << ": " #x << std::endl; std::abort(); } } while (false)
extern bool SUPER_FAST_SEARCH;
extern unsigned int CACHE_INVALID_MILIES;
constexpr auto sensitive = SearchCaseSensitivity::CaseSensitive;

static void search_tests() {
    std::wstring term;
    int a, b;
    CHECK(parse_search_command(L"<1,1>hit", &a, &b, &term));
    CHECK(a == 0 && b == 0 && term == L"hit");
    const std::wstring text = L"hithithit";
    const std::vector<int> starts{0, 3, 6};
    for (bool regex : {false, true}) {
        auto find = [&](int first, int last) {
            return regex ? search_regex_with_index(text, starts, term, sensitive, 1, first, last)
                         : search_text_with_index(text, starts, term, sensitive, 1, first, last);
        };
        auto range = find(a, b);
        CHECK(range.size() == 1 && range[0].page == 0);
        auto all = find(0, 999);
        CHECK(all.size() == 3);
        for (int i = 0; i < 3; ++i) {
            CHECK(all[i].page == (i + 1) % 3);
            CHECK(all[i].begin_index_in_page == 0 && all[i].end_index_in_page == 3);
        }
        CHECK(find(5, 7).empty() && find(2, 1).empty());
    }
    CHECK(!parse_search_command(L"<tag>", &a, &b, &term) && term == L"<tag>");
    CHECK(search_regex_with_index(L"xx", {0,0,1}, L"^x", sensitive, 0, 0, 2)[0].page == 1);
    CHECK(search_regex_with_index(L"ab", {0,1}, L"ab", sensitive, 0, 0, 1).empty());
    CHECK(search_text_with_index(L"ab", {0,1}, L"ab", sensitive, 0, 0, 1).empty());
    CHECK(search_regex_with_index(L"ab", {0}, L"^|b", sensitive, 0, 0, 0).size() == 1);
    CHECK(search_regex_with_index(L"ab", {0}, L"[", sensitive, 0, 0, 0).empty());
    CHECK(search_text_with_index(L"aaa", {0}, L"aa", sensitive, 0, 0, 0).size() == 2);
    CHECK(search_text_with_index(L"", {}, L"x", sensitive, 0, 0, 0).empty());
    std::cout << "Page boundaries, ranges, wrap order and empty matches passed" << std::endl;
}

template<typename Predicate> static void wait_for(Predicate done) {
    QElapsedTimer timer;
    timer.start();
    while (!done()) {
        CHECK(timer.elapsed() < 10000);
        QCoreApplication::processEvents();
        QThread::msleep(2);
    }
}

static bool cached(PdfRenderer& renderer) {
    std::wostringstream stream;
    auto previous = std::wcout.rdbuf(stream.rdbuf());
    renderer.debug();
    std::wcout.rdbuf(previous);
    return stream.str().find(L"fixture.pdf") != std::wstring::npos;
}

static void integration_tests(fz_context* ctx) {
    QTemporaryDir dir;
    CHECK(dir.isValid());
    auto file = dir.filePath("fixture.pdf");
    {
        QPdfWriter writer(file);
        QPainter painter(&writer);
        for (int i = 0; i < 33; ++i) {
            if (i) CHECK(writer.newPage());
            painter.drawText(300, 600, QString("needle %1").arg(i + 1));
        }
    }
    auto path = file.toStdWString();
    DatabaseManager db;
    auto local = dir.filePath("local.db").toStdWString();
    auto global = dir.filePath("global.db").toStdWString();
    CHECK(db.open(local, global));
    db.ensure_database_compatibility(local, global);
    // Fresh databases already have the current schema.
    db.set_version();
    CachedChecksummer checksums(nullptr);
    DocumentManager manager(ctx, &db, &checksums);
    DocumentView view(&db, &manager, &checksums);
    SUPER_FAST_SEARCH = false;
    auto redraw = std::make_shared<std::atomic_bool>(false);
    view.open_document(path, redraw, false);
    auto* doc = view.get_document();
    CHECK(doc && doc->num_pages() == 33);
    bool repaint = false;
    ZoomState zoom([&] { repaint = true; });
    zoom.begin_frame(doc, 1);
    CHECK(!zoom.pending(doc, 1) && zoom.pending(doc, 2));
    zoom.begin_frame(doc, 2);
    CHECK(zoom.preview() && zoom.pending(doc, 2));
    zoom.end_frame();
    wait_for([&] { return repaint; });
    CHECK(!zoom.preview() && zoom.pending(doc, 2));
    zoom.begin_frame(doc, 2);
    zoom.require_texture(false);
    zoom.require_texture(true);
    zoom.end_frame();
    CHECK(zoom.pending(doc, 2));
    zoom.begin_frame(doc, 2);
    zoom.require_texture(true);
    zoom.end_frame();
    CHECK(!zoom.pending(doc, 2));
    std::cout << "Zoom waits for timer and all visible textures" << std::endl;

    PdfRenderer renderer(2, ctx);
    renderer.start_threads();
    {
        PdfViewOpenGLWidget widget(&view, &renderer, nullptr, false, nullptr);
        widget.search_text(L"needle");
        widget.handle_escape();
        CHECK(!widget.search_pending());
        for (int i = 0; i < 10; ++i) {
            PdfViewOpenGLWidget other(&view, &renderer, nullptr, false, nullptr);
            other.search_text(L"needle");
        }
        widget.search_text(L"needle", sensitive, false, std::make_pair(0, 0));
        wait_for([&] { return !widget.search_pending(); });
        CHECK(widget.get_num_search_results() == 1);
        widget.search_text(L"needle");
        QThread::msleep(60);
        widget.cancel_search();
        widget.search_text(L"needle", sensitive, true, std::make_pair(1, 2));
        wait_for([&] { return !widget.search_pending(); });
        CHECK(widget.get_num_search_results() == 2);
        std::cout << "Background search, Escape, closed views and stale deliveries passed" << std::endl;
    }
    CACHE_INVALID_MILIES = 0;
    renderer.set_num_cached_pages(0);
    auto render = [&] {
        renderer.add_request(path, 0, true, 0.5f, 1, -1, 1, 1);
        wait_for([&] { return !renderer.is_busy(); });
        CHECK(cached(renderer));
    };
    render();
    QThread::msleep(4);
    renderer.delete_old_pages();
    CHECK(!cached(renderer));
    render();
    renderer.no_rerender = true;
    renderer.clear_cache();
    CHECK(!cached(renderer));
    for (int i = 0; i < 40; ++i) {
        renderer.add_request(path, i % 33, false, 0.8f, 1, i % 2, 1, 2);
        QThread::usleep(200);
        renderer.delete_old_pages(true, true);
    }
    wait_for([&] { return !renderer.is_busy(); });
    if (QGuiApplication::platformName() == "cocoa") {
        renderer.no_rerender = false;
        renderer.set_num_cached_pages(5);
        CACHE_INVALID_MILIES = 1000;
        extern Path shader_path;
        shader_path = Path(QFileInfo(__FILE__).absoluteDir().absoluteFilePath("../pdf_viewer/shaders").toStdWString());
        PdfViewOpenGLWidget widget(&view, &renderer, nullptr, false, nullptr);
        widget.setAttribute(Qt::WA_DontShowOnScreen);
        widget.resize(520, 650);
        widget.show();
        CHECK(!widget.grabFramebuffer().isNull());
        wait_for([&] { return !renderer.is_busy(); });
        widget.grabFramebuffer();
        view.set_zoom_level(1.25f, true);
        CHECK(widget.zoom_pending());
        widget.grabFramebuffer();
        CHECK(widget.zoom_pending());
        QThread::msleep(95);
        QCoreApplication::processEvents();
        wait_for([&] {
            widget.grabFramebuffer();
            return !widget.zoom_pending() && !renderer.is_busy();
        });
        CHECK(cached(renderer));
        widget.makeCurrent();
        renderer.delete_old_pages(true, true);
        widget.doneCurrent();
        std::cout << "OpenGL preview and deferred exact zoom passed" << std::endl;
    }
    renderer.join_threads();
    std::cout << "Zero cache, forced invalidation and concurrent renders passed" << std::endl;
    wait_for([&] { return !doc->get_is_indexing(); });
    SUPER_FAST_SEARCH = true;
    for (int i = 0; i < 6; ++i) {
        doc->reload("");
        doc->rotate();
        CHECK(doc->get_page_width(0) > 0);
        doc->rotate();
        CHECK(doc->get_page_width_median() > 0);
        doc->get_page_label(1);
    }
    wait_for([&] { return doc->is_super_fast_index_ready(); });
    CHECK(doc->search_text(L"needle", sensitive, 0, 0, 0).size() == 1);
    CHECK(doc->search_regex(L"needle", sensitive, 0, 1, 2).size() == 2);
    std::cout << "Reload, rotation and indexed search parity passed" << std::endl;
}

int main(int argc, char** argv) {
    QApplication app(argc, argv);
    search_tests();
    std::mutex mutexes[FZ_LOCK_MAX];
    fz_locks_context locks{mutexes,
        [](void* p, int i) { static_cast<std::mutex*>(p)[i].lock(); },
        [](void* p, int i) { static_cast<std::mutex*>(p)[i].unlock(); }};
    auto* ctx = fz_new_context(nullptr, &locks, FZ_STORE_DEFAULT);
    CHECK(ctx);
    fz_register_document_handlers(ctx);
    integration_tests(ctx);
    fz_drop_context(ctx);
}
