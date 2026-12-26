#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VisionBridgeClassification : NSObject
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, assign) float confidence;
@end

@interface VisionBridgePrimaryResult : NSObject
@property (nonatomic, assign) double aesOverall;
@property (nonatomic, assign) BOOL isUtility;
@property (nonatomic, assign) BOOL hasAestheticsScore;
@property (nonatomic, assign) BOOL hasSalientBox;
@property (nonatomic, assign) double salientX;
@property (nonatomic, assign) double salientY;
@property (nonatomic, assign) double salientW;
@property (nonatomic, assign) double salientH;
@property (nonatomic, copy) NSArray<VisionBridgeClassification *> *classifications;
@property (nonatomic, strong, nullable) id featurePrintToken;
@end

@interface VisionBridgeFaceResult : NSObject
@property (nonatomic, assign) NSInteger faceCount;
@property (nonatomic, assign) NSInteger smilingFaceCount;
@property (nonatomic, assign) NSInteger openEyesFaceCount;
@property (nonatomic, assign) NSInteger lookingAtCameraCount;
@property (nonatomic, assign) double bestFaceQuality;
@property (nonatomic, assign) double largestFaceArea;
@property (nonatomic, assign) double humanEmotionScore;
@property (nonatomic, assign) BOOL hasLargestFaceBox;
@property (nonatomic, assign) double faceX;
@property (nonatomic, assign) double faceY;
@property (nonatomic, assign) double faceW;
@property (nonatomic, assign) double faceH;
@end

@interface VisionBridgeOrientationResult : NSObject
@property (nonatomic, assign) double vote0;
@property (nonatomic, assign) double vote90;
@property (nonatomic, assign) double vote180;
@property (nonatomic, assign) double vote270;
@property (nonatomic, assign) NSInteger faceCount;
@property (nonatomic, assign) NSInteger poseCount;
@end

BOOL VisionBridgeSupportsAestheticsAPI(void);
VisionBridgeOrientationResult *VisionBridgeDetectFrameOrientation(CVPixelBufferRef pixelBuffer);
VisionBridgePrimaryResult *VisionBridgeAnalyzePrimary(CVPixelBufferRef pixelBuffer);
VisionBridgeFaceResult *VisionBridgeDetectFaces(CVPixelBufferRef pixelBuffer);
BOOL VisionBridgeFeaturePrintDistance(id a, id b, double *outDistance);

NS_ASSUME_NONNULL_END
