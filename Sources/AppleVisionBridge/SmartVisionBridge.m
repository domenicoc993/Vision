#import "SmartVisionBridge.h"
#import <CoreImage/CoreImage.h>
#import <Vision/Vision.h>

@implementation VisionBridgeClassification
@end

@implementation VisionBridgePrimaryResult
@end

@implementation VisionBridgeFaceResult
@end

@implementation VisionBridgeOrientationResult
@end

BOOL VisionBridgeSupportsAestheticsAPI(void) {
    if (@available(macOS 15.0, *)) {
        return YES;
    }
    return NO;
}

VisionBridgeOrientationResult *VisionBridgeDetectFrameOrientation(CVPixelBufferRef pixelBuffer) {
    VisionBridgeOrientationResult *result = [[VisionBridgeOrientationResult alloc] init];
    result.vote0 = 0.0;
    result.vote90 = 0.0;
    result.vote180 = 0.0;
    result.vote270 = 0.0;
    result.faceCount = 0;
    result.poseCount = 0;

    @autoreleasepool {
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:pixelBuffer orientation:kCGImagePropertyOrientationUp options:@{}];
        VNDetectFaceRectanglesRequest *faceReq = [[VNDetectFaceRectanglesRequest alloc] init];
        VNDetectHumanBodyPoseRequest *poseReq = [[VNDetectHumanBodyPoseRequest alloc] init];
        NSError *err = nil;
        if (![handler performRequests:@[faceReq, poseReq] error:&err]) {
            return result;
        }

        // 1. Face roll voting (area-weighted, empirically verified 16/16 on Vozza rotated + normal clips)
        NSArray<VNFaceObservation *> *faces = faceReq.results;
        result.faceCount = (NSInteger)faces.count;
        for (VNFaceObservation *f in faces) {
            if (f.roll == nil) { continue; }
            double deg = f.roll.doubleValue * 180.0 / M_PI;
            double norm = fmod(fmod(deg, 360.0) + 540.0, 360.0) - 180.0;
            double area = (double)(f.boundingBox.size.width * f.boundingBox.size.height);
            double w = fmin(3.0, fmax(0.6, sqrt(fmax(0.0, area)) * 12.0));
            if (fabs(norm) <= 35.0) {
                result.vote0 += w;
            } else if (fabs(norm - 90.0) <= 35.0) {
                result.vote90 += w;
            } else if (fabs(norm + 90.0) <= 35.0) {
                result.vote270 += w;
            } else if (fabs(fabs(norm) - 180.0) <= 35.0) {
                result.vote180 += w;
            }
        }

        // 2. Human body pose voting (hip/root -> nose/neck vector indicates true "UP")
        NSArray<VNHumanBodyPoseObservation *> *poses = poseReq.results;
        result.poseCount = (NSInteger)poses.count;
        for (VNHumanBodyPoseObservation *p in poses) {
            NSError *pErr = nil;
            NSDictionary<VNHumanBodyPoseObservationJointName, VNRecognizedPoint *> *pts = [p recognizedPointsForJointsGroupName:VNHumanBodyPoseObservationJointsGroupNameAll error:&pErr];
            if (!pts) { continue; }
            VNRecognizedPoint *top = pts[VNHumanBodyPoseObservationJointNameNose] ?: pts[VNHumanBodyPoseObservationJointNameNeck];
            VNRecognizedPoint *bot = pts[VNHumanBodyPoseObservationJointNameRoot] ?: pts[VNHumanBodyPoseObservationJointNameLeftHip] ?: pts[VNHumanBodyPoseObservationJointNameRightHip];
            if (!top || !bot || top.confidence <= 0.35f || bot.confidence <= 0.35f) { continue; }
            double dx = (double)(top.location.x - bot.location.x);
            double dy = (double)(top.location.y - bot.location.y);
            if (hypot(dx, dy) < 0.08) { continue; }
            double angDeg = atan2(dx, dy) * 180.0 / M_PI;
            if (fabs(angDeg) <= 35.0) {
                result.vote0 += 1.2;
            } else if (fabs(angDeg + 90.0) <= 35.0) {
                result.vote90 += 1.2;
            } else if (fabs(angDeg - 90.0) <= 35.0) {
                result.vote270 += 1.2;
            } else if (fabs(fabs(angDeg) - 180.0) <= 35.0) {
                result.vote180 += 1.2;
            }
        }
    }

    return result;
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

static CIDetector *VisionBridgeSharedFaceDetector(void) {
    static CIDetector *detector = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *opts = @{ CIDetectorAccuracy: CIDetectorAccuracyLow };
        detector = [CIDetector detectorOfType:CIDetectorTypeFace context:nil options:opts];
    });
    return detector;
}

VisionBridgeFaceResult *VisionBridgeDetectFaces(CVPixelBufferRef pixelBuffer) {
    VisionBridgeFaceResult *result = [[VisionBridgeFaceResult alloc] init];
    result.faceCount = 0;
    result.smilingFaceCount = 0;
    result.openEyesFaceCount = 0;
    result.lookingAtCameraCount = 0;
    result.bestFaceQuality = 0.0;
    result.largestFaceArea = 0.0;
    result.humanEmotionScore = 0.0;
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
                NSInteger lookingCount = 0;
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
                    if (f.yaw != nil && fabs(f.yaw.doubleValue) <= 0.45) {
                        lookingCount += 1;
                    }
                }
                result.bestFaceQuality = bestQ;
                result.largestFaceArea = (double)largestArea;
                result.lookingAtCameraCount = lookingCount;
                result.faceX = (double)largest.boundingBox.origin.x;
                result.faceY = (double)largest.boundingBox.origin.y;
                result.faceW = (double)largest.boundingBox.size.width;
                result.faceH = (double)largest.boundingBox.size.height;
                result.hasLargestFaceBox = YES;

                // Smile & open-eyes detection via CIDetector (fast ~1-2 ms on 480x320)
                NSInteger smileCount = 0;
                NSInteger openEyesCount = 0;
                CIDetector *det = VisionBridgeSharedFaceDetector();
                if (det != nil) {
                    CIImage *ci = [CIImage imageWithCVPixelBuffer:pixelBuffer];
                    NSDictionary *detOpts = @{
                        CIDetectorSmile: @YES,
                        CIDetectorEyeBlink: @YES
                    };
                    NSArray<CIFeature *> *ciFeatures = [det featuresInImage:ci options:detOpts];
                    for (CIFeature *feat in ciFeatures) {
                        if ([feat isKindOfClass:[CIFaceFeature class]]) {
                            CIFaceFeature *ff = (CIFaceFeature *)feat;
                            if (ff.hasSmile) {
                                smileCount += 1;
                            }
                            if (!ff.leftEyeClosed && !ff.rightEyeClosed) {
                                openEyesCount += 1;
                            }
                        }
                    }
                }
                result.smilingFaceCount = smileCount;
                result.openEyesFaceCount = openEyesCount;

                // Unified human emotion score (0.0 ... 1.0)
                double qNorm = fmin(1.0, fmax(0.0, bestQ / 0.50));
                double areaNorm = fmin(1.0, fmax(0.0, sqrt((double)largestArea) / 0.28));
                double smileComp = (smileCount >= 2) ? 1.0 : ((smileCount == 1) ? 0.78 : 0.0);
                double gazeComp = (lookingCount > 0 ? 0.6 : 0.0) + (openEyesCount > 0 ? 0.4 : 0.0);
                double emotion = 0.32 * qNorm + 0.34 * smileComp + 0.20 * gazeComp + 0.14 * areaNorm;
                if (bestQ < 0.14) {
                    emotion *= 0.55;
                }
                result.humanEmotionScore = fmin(1.0, fmax(0.0, emotion));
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
