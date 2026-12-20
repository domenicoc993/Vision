#import "OpticalFlowBridge.h"
#import <Vision/Vision.h>

CVPixelBufferRef _Nullable VisionBridgeCreateDenseOpticalFlow(CVPixelBufferRef prevPB, CVPixelBufferRef currPB) {
    VNGenerateOpticalFlowRequest *req = [[VNGenerateOpticalFlowRequest alloc] initWithTargetedCVPixelBuffer:currPB options:@{}];
    req.computationAccuracy = VNGenerateOpticalFlowRequestComputationAccuracyMedium;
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
