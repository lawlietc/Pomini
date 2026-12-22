#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>

static NSBitmapImageRep *RenderIcon(NSImage *icon, NSInteger size) {
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
        pixelsWide:size
        pixelsHigh:size
        bitsPerSample:8
        samplesPerPixel:4
        hasAlpha:YES
        isPlanar:NO
        colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:0
        bitsPerPixel:0];
    NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = context;
    [icon drawInRect:NSMakeRect(0, 0, size, size)
            fromRect:NSZeroRect
           operation:NSCompositingOperationCopy
            fraction:1];
    [NSGraphicsContext restoreGraphicsState];

    return bitmap;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 3) {
            fprintf(stderr, "Usage: render-icon source.svg output.icns\n");
            return 1;
        }

        NSImage *icon = [[NSImage alloc] initWithContentsOfFile:@(argv[1])];
        if (!icon.valid) {
            fprintf(stderr, "Could not load icon: %s\n", argv[1]);
            return 1;
        }

        NSArray<NSNumber *> *sizes = @[@16, @32, @128, @256, @512];
        NSURL *output = [NSURL fileURLWithPath:@(argv[2])];
        CGImageDestinationRef destination = CGImageDestinationCreateWithURL(
            (__bridge CFURLRef)output, CFSTR("com.apple.icns"), sizes.count * 2, NULL);
        if (!destination) {
            fprintf(stderr, "Could not create icon: %s\n", argv[2]);
            return 1;
        }

        for (NSNumber *size in sizes) {
            NSInteger points = size.integerValue;
            for (NSInteger scale = 1; scale <= 2; scale++) {
                @autoreleasepool {
                    NSBitmapImageRep *bitmap = RenderIcon(icon, points * scale);
                    NSDictionary *resolution = @{
                        (__bridge NSString *)kCGImagePropertyDPIWidth: @(72 * scale),
                        (__bridge NSString *)kCGImagePropertyDPIHeight: @(72 * scale),
                    };
                    CGImageDestinationAddImage(destination, bitmap.CGImage,
                                               (__bridge CFDictionaryRef)resolution);
                }
            }
        }

        BOOL saved = CGImageDestinationFinalize(destination);
        CFRelease(destination);
        if (!saved) {
            fprintf(stderr, "Could not write icon: %s\n", argv[2]);
            return 1;
        }
    }
    return 0;
}
