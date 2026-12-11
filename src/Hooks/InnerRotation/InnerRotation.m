// Mavskero fork: 内屏旋转限制 (InnerScreenRotation.m), kept in BHT settings under
// "inner_screen_rotation" (0 any direction, 1 portrait only, 2 landscape only; default 2).

#import "Core/BHTSettings.h"
#import "InnerScreenRotation.h"

__attribute__((constructor)) static void NFBInstallInnerRotation(void) {
    InnerScreenRotationInstall(^NSInteger {
        return [BHTSettings integerForKey:@"inner_screen_rotation"];
    });
}
