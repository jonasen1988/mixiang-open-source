#import "VaultCloudContainer.h"

CKContainer *VaultDefaultCloudContainer(void) {
  // CloudKit raises an Objective-C exception when the build lacks a usable
  // default container. Swift cannot catch it, including on local simulator builds.
  @try {
    return [CKContainer defaultContainer];
  } @catch (NSException *exception) {
    return nil;
  }
}
