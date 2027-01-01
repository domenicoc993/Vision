#import "OpticalFlowBridge.h"
#import <Vision/Vision.h>

CVPixelBufferRef _Nullable VisionBridgeCreateDenseOpticalFlow(CVPixelBufferRef prevPB, CVPixelBufferRef currPB) {
    return VisionBridgeCreateDenseOpticalFlowEx(prevPB, currPB, 2);
}

CVPixelBufferRef _Nullable VisionBridgeCreateDenseOpticalFlowEx(CVPixelBufferRef prevPB, CVPixelBufferRef currPB, NSInteger accuracyLevel) {
    VNGenerateOpticalFlowRequest *req = [[VNGenerateOpticalFlowRequest alloc] initWithTargetedCVPixelBuffer:currPB options:@{}];
    switch (accuracyLevel) {
        case 0:
            req.computationAccuracy = VNGenerateOpticalFlowRequestComputationAccuracyLow;
            break;
        case 1:
            req.computationAccuracy = VNGenerateOpticalFlowRequestComputationAccuracyMedium;
            break;
        case 3:
            req.computationAccuracy = VNGenerateOpticalFlowRequestComputationAccuracyVeryHigh;
            break;
        case 2:
        default:
            req.computationAccuracy = VNGenerateOpticalFlowRequestComputationAccuracyHigh;
            break;
    }
    req.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float;

    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:prevPB options:@{}];
    NSError *error = nil;
    if (![handler performRequests:@[req] error:&error]) {
        return NULL;
    }

    VNPixelBufferObservation *obs = req.results.firstObject;
    if (!obs || !obs.pixelBuffer) {
        return NULL;
    }
    CVPixelBufferRetain(obs.pixelBuffer);
    return obs.pixelBuffer;
}

CVPixelBufferRef _Nullable VisionBridgeCreatePersonMask(CVPixelBufferRef pixelBuffer) {
    if (!pixelBuffer) {
        return NULL;
    }
    VNGeneratePersonSegmentationRequest *req = [[VNGeneratePersonSegmentationRequest alloc] init];
    req.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelBalanced;
    req.outputPixelFormat = kCVPixelFormatType_OneComponent8;

    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:pixelBuffer options:@{}];
    NSError *error = nil;
    if (![handler performRequests:@[req] error:&error]) {
        return NULL;
    }

    VNPixelBufferObservation *obs = req.results.firstObject;
    if (!obs || !obs.pixelBuffer) {
        return NULL;
    }
    CVPixelBufferRetain(obs.pixelBuffer);
    return obs.pixelBuffer;
}

BOOL VisionBridgeDetectHorizonAngle(CGImageRef cgImage, double * _Nonnull outAngleRadians, float * _Nonnull outConfidence) {
    if (!cgImage || !outAngleRadians || !outConfidence) {
        return NO;
    }
    VNDetectHorizonRequest *req = [[VNDetectHorizonRequest alloc] init];
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:cgImage options:@{}];
    NSError *error = nil;
    if (![handler performRequests:@[req] error:&error]) {
        return NO;
    }

    VNHorizonObservation *obs = req.results.firstObject;
    if (!obs) {
        return NO;
    }
    *outAngleRadians = (double)obs.angle;
    *outConfidence = obs.confidence;
    return YES;
}

