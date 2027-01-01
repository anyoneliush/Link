#pragma once

// Newer Media Foundation enumeration declarations absent from MinGW-w64 14.0.0.
#if defined(__MINGW32__)

#include <guiddef.h>
#include <mfapi.h>
#include <mfidl.h>

// {1D39518C-E220-4DA8-A07F-BA172552D6B1}
static const GUID kTvMftEnumAdapterLuid = {
    0x1d39518c, 0xe220, 0x4da8, {0xa0, 0x7f, 0xba, 0x17, 0x25, 0x52, 0xd6, 0xb1}};

extern "C" HRESULT WINAPI MFTEnum2(
    GUID guidCategory,
    UINT32 Flags,
    const MFT_REGISTER_TYPE_INFO* pInputType,
    const MFT_REGISTER_TYPE_INFO* pOutputType,
    IMFAttributes* pAttributes,
    IMFActivate*** pppMFTActivate,
    UINT32* pcMFTActivate);

#endif
