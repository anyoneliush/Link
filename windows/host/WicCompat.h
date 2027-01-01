#pragma once

#include <wincodec.h>

namespace tv {

// Windows 8 added this interpolation mode with numeric value 4. MinGW-w64 14
// exposes the WIC types but not this enumerator.
#if defined(__MINGW32__)
inline constexpr WICBitmapInterpolationMode kWicBitmapHighQualityCubic =
    static_cast<WICBitmapInterpolationMode>(4);
#else
inline constexpr WICBitmapInterpolationMode kWicBitmapHighQualityCubic =
    WICBitmapInterpolationModeHighQualityCubic;
#endif

} // namespace tv
