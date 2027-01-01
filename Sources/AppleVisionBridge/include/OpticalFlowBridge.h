#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Generates a dense 2-component float32 optical flow CVPixelBuffer from `prevPB` to `currPB` using Apple Vision.framework (High accuracy).
/// Returns a retained CVPixelBuffer (caller takes ownership via CF_RETURNS_RETAINED) or NULL on failure.
CVPixelBufferRef _Nullable VisionBridgeCreateDenseOpticalFlow(CVPixelBufferRef prevPB, CVPixelBufferRef currPB) CF_RETURNS_RETAINED;

/// Generates a dense 2-component float32 optical flow CVPixelBuffer from `prevPB` to `currPB` with selectable accuracy:
/// `0 = Low`, `1 = Medium`, `2 = High`, `3 = VeryHigh`.
/// Returns a retained CVPixelBuffer (caller takes ownership via CF_RETURNS_RETAINED) or NULL on failure.
CVPixelBufferRef _Nullable VisionBridgeCreateDenseOpticalFlowEx(CVPixelBufferRef prevPB, CVPixelBufferRef currPB, NSInteger accuracyLevel) CF_RETURNS_RETAINED;

/// Generates a single-component 8-bit foreground person segmentation mask (`kCVPixelFormatType_OneComponent8`).
/// Returns a retained CVPixelBuffer (caller takes ownership via CF_RETURNS_RETAINED) or NULL on failure.
CVPixelBufferRef _Nullable VisionBridgeCreatePersonMask(CVPixelBufferRef pixelBuffer) CF_RETURNS_RETAINED;

/// Detects the horizon angle in a CGImage using `VNDetectHorizonRequest`.
/// `outAngleRadians` receives `VNHorizonObservation.angle` (radians). Returns YES on success.
BOOL VisionBridgeDetectHorizonAngle(CGImageRef cgImage, double * _Nonnull outAngleRadians, float * _Nonnull outConfidence);

NS_ASSUME_NONNULL_END

