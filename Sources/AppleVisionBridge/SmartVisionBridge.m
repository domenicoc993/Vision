#import "SmartVisionBridge.h"
#import <Vision/Vision.h>

@implementation VisionBridgeClassification
@end

@implementation VisionBridgePrimaryResult
@end

@implementation VisionBridgeFaceResult
@end

BOOL VisionBridgeSupportsAestheticsAPI(void) {
    if (@available(macOS 15.0, *)) {
        return YES;
    }
    return NO;
}

VisionBridgePrimaryResult *VisionBridgeAnalyzePrimary(CVPixelBufferRef pixelBuffer) {
    VisionBridgePrimaryResult *result = [[VisionBridgePrimaryResult alloc] init];
    result.aesOverall = 0.125;
    result.isUtility = NO;
    result.hasAestheticsScore = NO;
    result.hasSalientBox = NO;
    result.classifications = @[];
    result.featurePrintToken = nil;

    @autoreleasepool {
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:pixelBuffer options:@{}];

        // 1. Aesthetics (macOS 15+)
        if (@available(macOS 15.0, *)) {
            VNCalculateImageAestheticsScoresRequest *aesReq = [[VNCalculateImageAestheticsScoresRequest alloc] init];
            NSError *aesErr = nil;
            if ([handler performRequests:@[aesReq] error:&aesErr]) {
                VNImageAestheticsScoresObservation *obs = aesReq.results.firstObject;
                if (obs != nil) {
                    result.aesOverall = (double)obs.overallScore;
                    result.isUtility = obs.isUtility;
                    result.hasAestheticsScore = YES;
                }
            }
        }

        // 2. Attention-based saliency
        VNGenerateAttentionBasedSaliencyImageRequest *salReq = [[VNGenerateAttentionBasedSaliencyImageRequest alloc] init];
        NSError *salErr = nil;
        if ([handler performRequests:@[salReq] error:&salErr]) {
            VNSaliencyImageObservation *salObs = salReq.results.firstObject;
            NSArray<VNRectangleObservation *> *objs = salObs.salientObjects;
            if (objs.count > 0) {
                VNRectangleObservation *best = objs.firstObject;
                CGFloat bestArea = best.boundingBox.size.width * best.boundingBox.size.height;
                for (VNRectangleObservation *obj in objs) {
                    CGFloat area = obj.boundingBox.size.width * obj.boundingBox.size.height;
                    if (area > bestArea) {
                        bestArea = area;
                        best = obj;
                    }
                }
                result.salientX = (double)best.boundingBox.origin.x;
                result.salientY = (double)best.boundingBox.origin.y;
                result.salientW = (double)best.boundingBox.size.width;
                result.salientH = (double)best.boundingBox.size.height;
                result.hasSalientBox = YES;
            }
        }

        // 3. Classification labels (confidence >= 0.15, top 14)
        VNClassifyImageRequest *clsReq = [[VNClassifyImageRequest alloc] init];
        NSError *clsErr = nil;
        if ([handler performRequests:@[clsReq] error:&clsErr]) {
            NSMutableArray<VisionBridgeClassification *> *labels = [NSMutableArray array];
            for (VNClassificationObservation *obs in clsReq.results) {
                if (obs.confidence >= 0.15f) {
                    VisionBridgeClassification *item = [[VisionBridgeClassification alloc] init];
                    item.identifier = obs.identifier;
                    item.confidence = obs.confidence;
                    [labels addObject:item];
                }
            }
            [labels sortUsingComparator:^NSComparisonResult(VisionBridgeClassification *a, VisionBridgeClassification *b) {
                if (a.confidence > b.confidence) return NSOrderedAscending;
                if (a.confidence < b.confidence) return NSOrderedDescending;
                return NSOrderedSame;
            }];
            if (labels.count > 14) {
                result.classifications = [labels subarrayWithRange:NSMakeRange(0, 14)];
            } else {
                result.classifications = labels;
            }
        }

        // 4. FeaturePrint for anti-duplicate clustering
        VNGenerateImageFeaturePrintRequest *fpReq = [[VNGenerateImageFeaturePrintRequest alloc] init];
        NSError *fpErr = nil;
        if ([handler performRequests:@[fpReq] error:&fpErr]) {
            VNFeaturePrintObservation *fpObs = fpReq.results.firstObject;
            if (fpObs != nil) {
                result.featurePrintToken = fpObs;
            }
        }
    }

    return result;
}

VisionBridgeFaceResult *VisionBridgeDetectFaces(CVPixelBufferRef pixelBuffer) {
    VisionBridgeFaceResult *result = [[VisionBridgeFaceResult alloc] init];
    result.faceCount = 0;
    result.bestFaceQuality = 0.0;
    result.hasLargestFaceBox = NO;

    @autoreleasepool {
        VNDetectFaceCaptureQualityRequest *faceReq = [[VNDetectFaceCaptureQualityRequest alloc] init];
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:pixelBuffer options:@{}];
        NSError *err = nil;
        if ([handler performRequests:@[faceReq] error:&err]) {
            NSArray<VNFaceObservation *> *faces = faceReq.results;
            if (faces.count > 0) {
                result.faceCount = (NSInteger)faces.count;
                VNFaceObservation *largest = faces.firstObject;
                CGFloat largestArea = largest.boundingBox.size.width * largest.boundingBox.size.height;
                double bestQ = 0.0;
                for (VNFaceObservation *f in faces) {
                    CGFloat area = f.boundingBox.size.width * f.boundingBox.size.height;
                    if (area > largestArea) {
                        largestArea = area;
                        largest = f;
                    }
                    if (f.faceCaptureQuality != nil) {
                        double q = f.faceCaptureQuality.doubleValue;
                        if (q > bestQ) {
                            bestQ = q;
                        }
                    }
                }
                result.bestFaceQuality = bestQ;
                result.faceX = (double)largest.boundingBox.origin.x;
                result.faceY = (double)largest.boundingBox.origin.y;
                result.faceW = (double)largest.boundingBox.size.width;
                result.faceH = (double)largest.boundingBox.size.height;
                result.hasLargestFaceBox = YES;
            }
        }
    }

    return result;
}

BOOL VisionBridgeFeaturePrintDistance(id a, id b, double *outDistance) {
    if (outDistance == NULL) {
        return NO;
    }
    if (![a isKindOfClass:[VNFeaturePrintObservation class]] ||
        ![b isKindOfClass:[VNFeaturePrintObservation class]]) {
        return NO;
    }
    VNFeaturePrintObservation *fpA = (VNFeaturePrintObservation *)a;
    VNFeaturePrintObservation *fpB = (VNFeaturePrintObservation *)b;
    float dist = 0.0f;
    NSError *err = nil;
    if (![fpA computeDistance:&dist toFeaturePrintObservation:fpB error:&err]) {
        return NO;
    }
    *outDistance = (double)dist;
    return YES;
}
