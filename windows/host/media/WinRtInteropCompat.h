#pragma once

// MinGW-w64 14.0.0 ships most WinRT projections but lacks this interop header.
// These are the declarations from the Windows SDK header used by Link.
#if defined(__MINGW32__)

#include <inspectable.h>
#include <dxgi.h>

STDAPI CreateDirect3D11DeviceFromDXGIDevice(
    IDXGIDevice* dxgiDevice,
    IInspectable** graphicsDevice);
STDAPI CreateDirect3D11SurfaceFromDXGISurface(
    IDXGISurface* dxgiSurface,
    IInspectable** graphicsSurface);

namespace Windows {
namespace Graphics {
namespace DirectX {
namespace Direct3D11 {

struct __declspec(uuid("A9B3D012-3DF2-4EE3-B8D1-8695F457D3C1"))
    IDirect3DDxgiInterfaceAccess : public IUnknown {
    virtual HRESULT STDMETHODCALLTYPE GetInterface(REFIID iid, void** object) = 0;
};

} // namespace Direct3D11
} // namespace DirectX
} // namespace Graphics
} // namespace Windows

#endif
