#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Generates a dense 2-component float32 optical flow CVPixelBuffer from `prevPB` to `currPB` using Apple Vision.framework.
/// Returns a retained CVPixelBuffer (caller takes ownership via CF_RETURNS_RETAINED) or NULL on failure.
CVPixelBufferRef _Nullable VisionBridgeCreateDenseOpticalFlow(CVPixelBufferRef prevPB, CVPixelBufferRef currPB) CF_RETURNS_RETAINED;

NS_ASSUME_NONNULL_END
