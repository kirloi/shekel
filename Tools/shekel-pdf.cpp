// shekel-pdf: makes a PDF smaller by re-encoding the images inside it.
//
// Everything else (text, fonts, links, bookmarks, forms, tags) is copied
// object by object through qpdf, never redrawn. That is why this exists instead
// of printing the file to a new PDF, which would flatten those parts.
//
// usage: shekel-pdf [--quality N --dpi N | --lossless] in.pdf out.pdf
// exit:  0 written, 2 error, 3 refused (signed or encrypted)

#include <qpdf/Buffer.hh>
#include <qpdf/Pl_Flate.hh>
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFMatrix.hh>
#include <qpdf/QPDFObjectHandle.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QPDFPageObjectHelper.hh>
#include <qpdf/QPDFWriter.hh>

#include <algorithm>
#include <cmath>
#include <csetjmp>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <future>
#include <map>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include <jpeglib.h>

using Handle = QPDFObjectHandle;

struct Placement { double width = 0, height = 0; }; // points, largest use
using Placements = std::map<QPDFObjGen, Placement>;

// Follows the transformation matrix through a content stream to learn how large
// each image is drawn, which is what its effective DPI depends on.
class PlacementFinder: public Handle::ParserCallbacks
{
  public:
    PlacementFinder(Handle resources, QPDFMatrix ctm, Placements& out, int depth) :
        resources(resources), ctm(ctm), out(out), depth(depth) {}

    void handleObject(Handle object, size_t, size_t) override
    {
        if (!object.isOperator()) {
            operands.push_back(object);
            return;
        }
        auto op = object.getOperatorValue();
        if (op == "q") {
            stack.push_back(ctm);
        } else if (op == "Q") {
            if (!stack.empty()) {
                ctm = stack.back();
                stack.pop_back();
            }
        } else if (op == "cm" && operands.size() == 6) {
            double v[6];
            for (int i = 0; i < 6; ++i) {
                v[i] = operands[i].isNumber() ? operands[i].getNumericValue() : 0;
            }
            ctm.concat(QPDFMatrix(v[0], v[1], v[2], v[3], v[4], v[5]));
        } else if (op == "Do" && operands.size() == 1 && operands[0].isName()) {
            draw(operands[0].getName());
        }
        operands.clear();
    }
    void handleEOF() override {}

  private:
    void draw(std::string const& name)
    {
        auto xobjects = resources.isDictionary() ? resources.getKey("/XObject") : Handle::newNull();
        auto xobject = xobjects.isDictionary() ? xobjects.getKey(name) : Handle::newNull();
        if (!xobject.isStream()) {
            return;
        }
        auto dict = xobject.getDict();
        auto subtype = dict.getKey("/Subtype");
        if (subtype.isNameAndEquals("/Image")) {
            auto& p = out[xobject.getObjGen()];
            p.width = std::max(p.width, std::hypot(ctm.a, ctm.b));
            p.height = std::max(p.height, std::hypot(ctm.c, ctm.d));
        } else if (subtype.isNameAndEquals("/Form") && depth < 12) {
            auto inner = ctm;
            if (dict.getKey("/Matrix").isMatrix()) {
                inner.concat(QPDFMatrix(dict.getKey("/Matrix").getArrayAsMatrix()));
            }
            auto own = dict.getKey("/Resources");
            PlacementFinder finder(own.isDictionary() ? own : resources, inner, out, depth + 1);
            xobject.parseAsContents(&finder);
        }
    }

    Handle resources;
    QPDFMatrix ctm;
    Placements& out;
    int depth;
    std::vector<QPDFMatrix> stack;
    std::vector<Handle> operands;
};

struct Pixels
{
    int width, height, channels;
    std::vector<unsigned char> data;
};

// Area average: every source pixel counts, so thin lines fade instead of vanishing.
static Pixels shrink(Pixels const& in, int width, int height)
{
    Pixels out{width, height, in.channels, std::vector<unsigned char>(size_t(width) * height * in.channels)};
    double sx = double(in.width) / width, sy = double(in.height) / height;
    std::vector<double> sum(in.channels);
    for (int y = 0; y < height; ++y) {
        double y0 = y * sy, y1 = std::min<double>(in.height, y0 + sy);
        for (int x = 0; x < width; ++x) {
            double x0 = x * sx, x1 = std::min<double>(in.width, x0 + sx), area = 0;
            std::fill(sum.begin(), sum.end(), 0);
            for (int j = int(y0); j < y1; ++j) {
                double wy = std::min<double>(j + 1, y1) - std::max<double>(j, y0);
                for (int i = int(x0); i < x1; ++i) {
                    double w = wy * (std::min<double>(i + 1, x1) - std::max<double>(i, x0));
                    auto* p = &in.data[(size_t(j) * in.width + i) * in.channels];
                    for (int c = 0; c < in.channels; ++c) {
                        sum[c] += w * p[c];
                    }
                    area += w;
                }
            }
            for (int c = 0; c < in.channels; ++c) {
                out.data[(size_t(y) * width + x) * in.channels + c] =
                    static_cast<unsigned char>(std::clamp(sum[c] / area + 0.5, 0.0, 255.0));
            }
        }
    }
    return out;
}

struct JpegError { jpeg_error_mgr base; jmp_buf jump; };

static std::string encodeJpeg(Pixels const& image, int quality, bool fullChroma)
{
    jpeg_compress_struct c;
    JpegError error;
    unsigned char* buffer = nullptr;
    unsigned long size = 0;
    c.err = jpeg_std_error(&error.base);
    error.base.error_exit = [](j_common_ptr info) {
        longjmp(reinterpret_cast<JpegError*>(info->err)->jump, 1);
    };
    if (setjmp(error.jump)) {
        jpeg_destroy_compress(&c);
        free(buffer);
        return {};
    }
    jpeg_create_compress(&c);
    jpeg_mem_dest(&c, &buffer, &size);
    c.image_width = image.width;
    c.image_height = image.height;
    c.input_components = image.channels;
    c.in_color_space = image.channels == 1 ? JCS_GRAYSCALE : JCS_RGB;
    jpeg_set_defaults(&c);
    jpeg_set_quality(&c, quality, TRUE);
    if (fullChroma && image.channels == 3) {
        c.comp_info[0].h_samp_factor = c.comp_info[0].v_samp_factor = 1;
    }
    jpeg_start_compress(&c, TRUE);
    while (c.next_scanline < c.image_height) {
        auto* row = const_cast<unsigned char*>(
            &image.data[size_t(c.next_scanline) * image.width * image.channels]);
        jpeg_write_scanlines(&c, &row, 1);
    }
    jpeg_finish_compress(&c);
    std::string result(reinterpret_cast<char*>(buffer), size);
    jpeg_destroy_compress(&c);
    free(buffer);
    return result;
}

static int channelsOf(Handle space)
{
    if (space.isNameAndEquals("/DeviceRGB")) return 3;
    if (space.isNameAndEquals("/DeviceGray")) return 1;
    if (space.isArray() && space.getArrayNItems() >= 2) {
        auto family = space.getArrayItem(0);
        if (family.isNameAndEquals("/CalRGB")) return 3;
        if (family.isNameAndEquals("/CalGray")) return 1;
        if (family.isNameAndEquals("/ICCBased") && space.getArrayItem(1).isStream()) {
            auto n = space.getArrayItem(1).getDict().getKey("/N");
            int channels = n.isInteger() ? n.getIntValueAsInt() : 0;
            return channels == 1 || channels == 3 ? channels : 0;
        }
    }
    return 0; // CMYK, indexed, spot and Lab images are left as they are
}

static bool readPixels(Handle image, Pixels& out)
{
    auto dict = image.getDict();
    auto w = dict.getKey("/Width"), h = dict.getKey("/Height"), bits = dict.getKey("/BitsPerComponent");
    if (!w.isInteger() || !h.isInteger() || !bits.isInteger() || bits.getIntValue() != 8) return false;
    if (dict.hasKey("/Decode") || dict.getKey("/Mask").isArray()) return false;
    out.width = w.getIntValueAsInt();
    out.height = h.getIntValueAsInt();
    out.channels = channelsOf(dict.getKey("/ColorSpace"));
    if (out.channels == 0 || out.width < 1 || out.height < 1) return false;
    std::shared_ptr<Buffer> raw;
    try {
        raw = image.getStreamData(qpdf_dl_all);
    } catch (std::exception&) {
        return false; // a filter qpdf can't decode (JPEG 2000, JBIG2, fax)
    }
    size_t need = size_t(out.width) * out.height * out.channels;
    if (raw->getSize() < need) return false;
    out.data.assign(raw->getBuffer(), raw->getBuffer() + need);
    return true;
}

static bool hasFilter(Handle dict, char const* name)
{
    auto filter = dict.getKey("/Filter");
    if (filter.isNameAndEquals(name)) return true;
    if (filter.isArray()) {
        for (int i = 0; i < filter.getArrayNItems(); ++i) {
            if (filter.getArrayItem(i).isNameAndEquals(name)) return true;
        }
    }
    return false;
}

static void setSize(Handle image, Pixels const& pixels)
{
    image.getDict().replaceKey("/Width", Handle::newInteger(pixels.width));
    image.getDict().replaceKey("/Height", Handle::newInteger(pixels.height));
}

int main(int argc, char* argv[])
{
    int quality = 80, dpi = 200;
    bool lossless = false;
    std::vector<std::string> files;
    for (int i = 1; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--lossless") lossless = true;
        else if (arg == "--quality" && i + 1 < argc) quality = std::clamp(atoi(argv[++i]), 1, 100);
        else if (arg == "--dpi" && i + 1 < argc) dpi = std::clamp(atoi(argv[++i]), 36, 2400);
        else files.push_back(arg);
    }
    if (files.size() != 2) {
        std::cerr << "usage: shekel-pdf [--quality N --dpi N | --lossless] in.pdf out.pdf\n";
        return 2;
    }

    try {
        QPDF pdf;
        pdf.setSuppressWarnings(true);
        try {
            pdf.processFile(files[0].c_str());
        } catch (QPDFExc& e) {
            if (e.getErrorCode() == qpdf_e_password) {
                std::cerr << "encrypted\n";
                return 3;
            }
            throw;
        }
        if (pdf.isEncrypted()) {
            std::cerr << "encrypted\n";
            return 3;
        }

        std::vector<Handle> images;
        std::set<QPDFObjGen> masks;
        for (auto& object: pdf.getAllObjects()) {
            // Any rewrite breaks a digital signature, so a signed file is refused.
            if (object.isDictionary() && object.hasKey("/ByteRange") && object.hasKey("/Contents")) {
                std::cerr << "signed\n";
                return 3;
            }
            if (object.isStream() && object.getDict().getKey("/Subtype").isNameAndEquals("/Image")) {
                images.push_back(object);
                for (auto key: {"/SMask", "/Mask"}) {
                    auto mask = object.getDict().getKey(key);
                    if (mask.isStream()) masks.insert(mask.getObjGen());
                }
            }
        }

        if (!lossless) {
            Placements placements;
            for (auto& page: QPDFPageDocumentHelper(pdf).getAllPages()) {
                auto unit = page.getObjectHandle().getKey("/UserUnit");
                double scale = unit.isNumber() ? unit.getNumericValue() : 1;
                PlacementFinder finder(
                    page.getAttribute("/Resources", false), QPDFMatrix(scale, 0, 0, scale, 0, 0), placements, 0);
                page.parseContents(&finder);
            }

            // qpdf isn't thread-safe, so reading and replacing stay here and only the
            // slow part, encoding, runs in parallel. A batch at a time, because the
            // decoded pixels of a whole book wouldn't fit in memory.
            struct Job
            {
                Handle image;
                Pixels pixels;
                double factor;
                bool resize;
                size_t before;
                std::future<std::string> jpeg;
            };
            auto finish = [&](Job& job) {
                auto jpeg = job.jpeg.get();
                auto& image = job.image;
                auto& pixels = job.pixels;
                bool resize = job.resize;
                auto dict = image.getDict();
                if (jpeg.empty() || jpeg.size() > job.before * 0.95) return;

                image.replaceStreamData(jpeg, Handle::newName("/DCTDecode"), Handle::newNull());
                setSize(image, pixels);

                auto mask = dict.getKey("/SMask");
                Pixels alpha;
                if (resize && mask.isStream() && !mask.getDict().hasKey("/Matte") && readPixels(mask, alpha) &&
                    alpha.width > pixels.width && alpha.height > pixels.height) {
                    alpha = shrink(alpha, pixels.width, pixels.height);
                    mask.replaceStreamData(
                        std::string(alpha.data.begin(), alpha.data.end()), Handle::newNull(), Handle::newNull());
                    setSize(mask, alpha);
                }
            };

            size_t limit = std::max(2u, std::thread::hardware_concurrency() / 2);
            std::vector<std::unique_ptr<Job>> batch;
            auto flush = [&] {
                for (auto& job: batch) finish(*job);
                batch.clear();
            };
            for (auto& image: images) {
                if (masks.count(image.getObjGen())) continue;
                auto job = std::make_unique<Job>();
                job->image = image;
                auto& pixels = job->pixels;
                if (!readPixels(image, pixels)) continue;

                // An image not found on a page (a pattern, an annotation) keeps its
                // size: its printed size is unknown.
                double factor = 1;
                auto place = placements.find(image.getObjGen());
                if (place != placements.end() && place->second.width > 0 && place->second.height > 0) {
                    factor = std::max(
                        place->second.width / 72 * dpi / pixels.width,
                        place->second.height / 72 * dpi / pixels.height);
                }
                job->factor = factor;
                // Just above the target the resampling blur costs more than it saves.
                job->resize = factor < 0.85;
                job->before = image.getRawStreamData()->getSize();
                bool photo = hasFilter(image.getDict(), "/DCTDecode");
                job->jpeg = std::async(std::launch::async, [&job = *job, quality, photo] {
                    auto target = [&](int n) { return std::max(1, int(std::lround(n * job.factor))); };
                    auto& p = job.pixels;
                    if (job.resize) p = shrink(p, target(p.width), target(p.height));
                    return encodeJpeg(p, quality, !photo);
                });
                batch.push_back(std::move(job));
                if (batch.size() >= limit) flush();
            }
            flush();

        }

        // Level 9 takes twice as long as 6 for under 1% less.
        Pl_Flate::setCompressionLevel(lossless ? 9 : 6);
        QPDFWriter writer(pdf, files[1].c_str());
        writer.setObjectStreamMode(qpdf_o_generate);
        writer.setCompressStreams(true);
        writer.setDecodeLevel(qpdf_dl_generalized);
        writer.setRecompressFlate(true);
        writer.write();
        return 0;
    } catch (std::exception& e) {
        std::cerr << e.what() << "\n";
        return 2;
    }
}
