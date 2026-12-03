/* Creates real Direct3D 9 / 11 / 12 devices and prints what it got.
 * Output lines: "d3d9 ok|fail ...", "d3d11 ok|fail ...", "d3d12 ok|fail ...". */
#define COBJMACROS
#define INITGUID
#include <stdio.h>
#include <windows.h>
#include <d3d9.h>
#include <dxgi.h>
#include <d3d11.h>
#include <d3d12.h>

static void probe_dxgi(void)
{
    IDXGIFactory1 *f; IDXGIAdapter1 *a; DXGI_ADAPTER_DESC1 d; UINT i;
    if (FAILED(CreateDXGIFactory1(&IID_IDXGIFactory1, (void **)&f))) { printf("dxgi fail\n"); return; }
    for (i = 0; IDXGIFactory1_EnumAdapters1(f, i, &a) == S_OK; i++) {
        IDXGIAdapter1_GetDesc1(a, &d);
        printf("adapter %u: %ls (vendor 0x%04x, %u MB)\n", i, d.Description, d.VendorId,
               (unsigned)(d.DedicatedVideoMemory >> 20));
        IDXGIAdapter1_Release(a);
    }
    IDXGIFactory1_Release(f);
}

static int probe_d3d9(void)
{
    IDirect3D9 *d = Direct3DCreate9(D3D_SDK_VERSION);
    D3DADAPTER_IDENTIFIER9 id;
    if (!d) { printf("d3d9 fail\n"); return 1; }
    IDirect3D9_GetAdapterIdentifier(d, 0, 0, &id);
    printf("d3d9 ok %s\n", id.Description);
    IDirect3D9_Release(d);
    return 0;
}

static int probe_d3d11(void)
{
    ID3D11Device *dev; D3D_FEATURE_LEVEL fl;
    HRESULT hr = D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0,
                                   D3D11_SDK_VERSION, &dev, &fl, NULL);
    if (FAILED(hr)) { printf("d3d11 fail 0x%08lx\n", hr); return 1; }
    printf("d3d11 ok feature_level=%x\n", fl);
    ID3D11Device_Release(dev);
    return 0;
}

static int probe_d3d12(void)
{
    ID3D12Device *dev;
    HRESULT hr = D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&dev);
    if (FAILED(hr)) { printf("d3d12 fail 0x%08lx\n", hr); return 1; }
    printf("d3d12 ok\n");
    ID3D12Device_Release(dev);
    return 0;
}

int main(int argc, char **argv)
{
    int fails = 0;
    setvbuf(stdout, NULL, _IONBF, 0);
    probe_dxgi();
    fails += probe_d3d9();
    fails += probe_d3d11();
    if (argc < 2 || strcmp(argv[1], "--no-d3d12")) fails += probe_d3d12();
    return fails;
}
