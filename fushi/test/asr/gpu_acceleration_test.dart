import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/asr_host/gpu_acceleration.dart';
import 'package:fushi/src/asr_host/gpu_runtime_pack.dart';
import 'package:fushi_asr_onnx_ffi/asr_onnx_ffi.dart'
    show CudaDevice, CudaProbe;
import 'package:fushi_compute/fushi_compute.dart' show FfcUpscaleBackend;

CudaProbe _probe({int? driver, int major = 8, int minor = 9}) => CudaProbe(
  driverVersion: driver,
  devices: driver == null
      ? const <CudaDevice>[]
      : <CudaDevice>[
          CudaDevice(
            index: 0,
            name: 'NVIDIA GeForce RTX 4070 Ti',
            computeMajor: major,
            computeMinor: minor,
            totalMemBytes: 12 << 30,
          ),
        ],
);

const GpuDetection _nvidia = GpuDetection(
  cuda: CudaProbe(
    driverVersion: 13000,
    devices: <CudaDevice>[
      CudaDevice(
        index: 0,
        name: 'NVIDIA GeForce RTX 4070 Ti',
        computeMajor: 8,
        computeMinor: 9,
        totalMemBytes: 12 << 30,
      ),
    ],
  ),
  hasHardwareAdapter: true,
);

final GpuDetection _otherGpu = GpuDetection(
  cuda: _probe(),
  hasHardwareAdapter: true,
);

final GpuDetection _noGpu = GpuDetection(
  cuda: _probe(),
  hasHardwareAdapter: false,
);

void main() {
  group('isCudaEligible', () {
    test('驱动 ≥ 13000 且 sm_75+ 才算', () {
      expect(isCudaEligible(_probe(driver: 13000)), isTrue);
      expect(isCudaEligible(_probe(driver: 12080)), isFalse);
      expect(
        isCudaEligible(_probe(driver: 13000, major: 6, minor: 1)),
        isFalse,
      );
      expect(isCudaEligible(_probe(driver: 13000, major: 7, minor: 5)), isTrue);
      expect(isCudaEligible(_probe()), isFalse);
    });
  });

  group('detectGpuRuntime / resolveGpuRuntime', () {
    test('自动：达标 N 卡 CUDA，其它硬件显卡 DirectML，没有显卡 CPU', () {
      expect(detectGpuRuntime(_nvidia), GpuRuntimeKind.cuda);
      expect(detectGpuRuntime(_otherGpu), GpuRuntimeKind.directml);
      expect(detectGpuRuntime(_noGpu), isNull);
    });

    test('显式选择不会落到跑不起来的环境上', () {
      expect(
        resolveGpuRuntime(GpuRuntimePreference.cuda, _otherGpu),
        isNull,
        reason: '不达标的卡不该下 0.9 GB 的 CUDA',
      );
      expect(
        resolveGpuRuntime(GpuRuntimePreference.directml, _nvidia),
        GpuRuntimeKind.directml,
      );
      expect(resolveGpuRuntime(GpuRuntimePreference.directml, _noGpu), isNull);
      expect(resolveGpuRuntime(GpuRuntimePreference.off, _nvidia), isNull);
    });
  });

  group('effectiveGpuRuntime（只在已装好的里挑）', () {
    test('目标装好了就用目标', () {
      expect(
        effectiveGpuRuntime(
          GpuRuntimePreference.auto,
          _nvidia,
          <GpuRuntimeKind>{GpuRuntimeKind.cuda, GpuRuntimeKind.directml},
        ),
        GpuRuntimeKind.cuda,
      );
    });

    test('N 卡老用户：自动档只补了 DirectML，先用 DirectML 而不是 CPU', () {
      expect(
        effectiveGpuRuntime(
          GpuRuntimePreference.auto,
          _nvidia,
          <GpuRuntimeKind>{GpuRuntimeKind.directml},
        ),
        GpuRuntimeKind.directml,
      );
    });

    test('显式 CUDA 不偷偷换成 DirectML；关闭就是 CPU', () {
      expect(
        effectiveGpuRuntime(
          GpuRuntimePreference.cuda,
          _nvidia,
          <GpuRuntimeKind>{GpuRuntimeKind.directml},
        ),
        isNull,
      );
      expect(
        effectiveGpuRuntime(GpuRuntimePreference.off, _nvidia, <GpuRuntimeKind>{
          GpuRuntimeKind.cuda,
          GpuRuntimeKind.directml,
        }),
        isNull,
      );
    });

    test('什么都没装：CPU', () {
      expect(
        effectiveGpuRuntime(
          GpuRuntimePreference.auto,
          _otherGpu,
          const <GpuRuntimeKind>{},
        ),
        isNull,
      );
    });
  });

  group('GpuAccelerationStatus.restartRequired', () {
    test('该生效的已装好却没生效才要重启', () {
      const GpuAccelerationStatus pending = GpuAccelerationStatus(
        supportedPlatform: true,
        preference: GpuRuntimePreference.auto,
        effective: GpuRuntimeKind.directml,
        installed: <GpuRuntimeKind>{GpuRuntimeKind.directml},
      );
      expect(pending.restartRequired, isTrue);
      const GpuAccelerationStatus live = GpuAccelerationStatus(
        supportedPlatform: true,
        preference: GpuRuntimePreference.auto,
        effective: GpuRuntimeKind.directml,
        installed: <GpuRuntimeKind>{GpuRuntimeKind.directml},
        active: GpuRuntimeKind.directml,
      );
      expect(live.restartRequired, isFalse);
      const GpuAccelerationStatus failed = GpuAccelerationStatus(
        supportedPlatform: true,
        preference: GpuRuntimePreference.auto,
        effective: GpuRuntimeKind.cuda,
        installed: <GpuRuntimeKind>{GpuRuntimeKind.cuda},
        error: 'cudnn missing',
      );
      expect(failed.restartRequired, isFalse, reason: '失败要显示原因，不是重启');
    });
  });

  group('diagnoseCudaIneligibility / diagnoseGpuIneligibility', () {
    test('达标 N 卡返回 eligible', () {
      expect(
        diagnoseCudaIneligibility(_nvidia).reason,
        GpuIneligibleReason.none,
      );
      expect(
        diagnoseGpuIneligibility(GpuRuntimePreference.auto, _nvidia).reason,
        GpuIneligibleReason.none,
      );
    });

    test('驱动过旧（CUDA < 13.0）携带驱动版本标签', () {
      final GpuDetection oldDriver = GpuDetection(
        cuda: _probe(driver: 12080, major: 8, minor: 9),
        hasHardwareAdapter: true,
      );
      final GpuIneligibilityDiagnosis diag = diagnoseCudaIneligibility(
        oldDriver,
      );
      expect(diag.reason, GpuIneligibleReason.nvidiaDriverTooOld);
      expect(diag.driverCudaVersionLabel, '12.8');
      expect(
        diagnoseGpuIneligibility(GpuRuntimePreference.cuda, oldDriver).reason,
        GpuIneligibleReason.nvidiaDriverTooOld,
      );
      // 自动档虽可退回 DirectML，但 diagnoseCudaIneligibility 仍应给出升级驱动诊断。
      expect(
        diagnoseGpuIneligibility(GpuRuntimePreference.auto, oldDriver).reason,
        GpuIneligibleReason.none,
      );
    });

    test('显卡架构低于 sm_75 返回 nvidiaGpuTooOld 并带计算能力标签', () {
      final GpuDetection pascal = GpuDetection(
        cuda: _probe(driver: 13000, major: 6, minor: 1),
        hasHardwareAdapter: true,
      );
      final GpuIneligibilityDiagnosis diag = diagnoseCudaIneligibility(pascal);
      expect(diag.reason, GpuIneligibleReason.nvidiaGpuTooOld);
      expect(diag.maxSmLabel, '6.1');
    });

    test('无 N 卡时 missing nvcuda.dll 归为 noNvidiaGpu，其余探测错归 cudaProbeFailed', () {
      const GpuDetection missingDll = GpuDetection(
        cuda: CudaProbe(
          driverVersion: null,
          devices: <CudaDevice>[],
          error: 'Failed to load nvcuda.dll (error 126: module not found)',
        ),
        hasHardwareAdapter: true,
      );
      expect(
        diagnoseCudaIneligibility(missingDll).reason,
        GpuIneligibleReason.noNvidiaGpu,
      );
      const GpuDetection brokenDriver = GpuDetection(
        cuda: CudaProbe(
          driverVersion: null,
          devices: <CudaDevice>[],
          error: 'cuInit returned CUDA_ERROR_UNKNOWN (999)',
        ),
        hasHardwareAdapter: true,
      );
      final GpuIneligibilityDiagnosis failed = diagnoseCudaIneligibility(
        brokenDriver,
      );
      expect(failed.reason, GpuIneligibleReason.cudaProbeFailed);
      expect(failed.probeError, contains('cuInit'));
    });

    test('无硬件显卡时 auto / directml 返回 noHardwareAdapter；off 返回 eligible', () {
      expect(
        diagnoseGpuIneligibility(GpuRuntimePreference.auto, _noGpu).reason,
        GpuIneligibleReason.noHardwareAdapter,
      );
      expect(
        diagnoseGpuIneligibility(GpuRuntimePreference.directml, _noGpu).reason,
        GpuIneligibleReason.noHardwareAdapter,
      );
      expect(
        diagnoseGpuIneligibility(GpuRuntimePreference.off, _noGpu).reason,
        GpuIneligibleReason.none,
      );
    });
  });

  group('classifyWindowsCpuFallback', () {
    test(
      '按 preferenceOff > runtimeError > restartRequired > notInstalled > 硬件不达标 归类',
      () {
        expect(
          classifyWindowsCpuFallback(
            const GpuAccelerationStatus(
              supportedPlatform: true,
              preference: GpuRuntimePreference.off,
            ),
          ).reason,
          GpuFallbackReason.preferenceOff,
        );

        final err = classifyWindowsCpuFallback(
          const GpuAccelerationStatus(
            supportedPlatform: true,
            preference: GpuRuntimePreference.auto,
            target: GpuRuntimeKind.cuda,
            effective: GpuRuntimeKind.cuda,
            installed: <GpuRuntimeKind>{GpuRuntimeKind.cuda},
            error: 'cudnn init failed',
          ),
        );
        expect(err.reason, GpuFallbackReason.runtimeError);
        expect(err.detail, 'cudnn init failed');
        expect(err.missingRuntime, GpuRuntimeKind.cuda);

        final restart = classifyWindowsCpuFallback(
          const GpuAccelerationStatus(
            supportedPlatform: true,
            preference: GpuRuntimePreference.auto,
            target: GpuRuntimeKind.directml,
            effective: GpuRuntimeKind.directml,
            installed: <GpuRuntimeKind>{GpuRuntimeKind.directml},
          ),
        );
        expect(restart.reason, GpuFallbackReason.restartRequired);
        expect(restart.missingRuntime, GpuRuntimeKind.directml);

        final missing = classifyWindowsCpuFallback(
          const GpuAccelerationStatus(
            supportedPlatform: true,
            preference: GpuRuntimePreference.auto,
            target: GpuRuntimeKind.cuda,
          ),
        );
        expect(missing.reason, GpuFallbackReason.runtimeNotInstalled);
        expect(missing.missingRuntime, GpuRuntimeKind.cuda);

        final oldDriver = classifyWindowsCpuFallback(
          GpuAccelerationStatus(
            supportedPlatform: true,
            preference: GpuRuntimePreference.cuda,
            detection: GpuDetection(
              cuda: _probe(driver: 12060),
              hasHardwareAdapter: true,
            ),
          ),
        );
        expect(oldDriver.reason, GpuFallbackReason.nvidiaDriverTooOld);
        expect(oldDriver.detail, '12.6');
      },
    );
  });

  group('resolveLinuxOrtLibraryPath', () {
    test(
      '优先级：已绑定 > ASR_ONNXRUNTIME_LIB > <exe>/lib/libonnxruntime.so.1 > 裸名',
      () {
        expect(
          resolveLinuxOrtLibraryPath(
            boundPath: '/already/bound/libonnxruntime.so.1',
            environment: const <String, String>{
              'ASR_ONNXRUNTIME_LIB': '/env/libonnxruntime.so',
            },
            executablePath: '/opt/fushi/fushi',
            fileExists: (_) => true,
          ),
          '/already/bound/libonnxruntime.so.1',
        );
        expect(
          resolveLinuxOrtLibraryPath(
            environment: const <String, String>{
              'ASR_ONNXRUNTIME_LIB': '/env/libonnxruntime.so',
            },
            executablePath: '/opt/fushi/fushi',
            fileExists: (String path) => path == '/env/libonnxruntime.so',
          ),
          '/env/libonnxruntime.so',
        );
        expect(
          resolveLinuxOrtLibraryPath(
            environment: const <String, String>{},
            executablePath: '/opt/fushi/fushi',
            // 上游用宿主的路径分隔符拼候选：测试在 Windows 上跑时按 `/` 归一再比。
            fileExists: (String path) =>
                path.replaceAll(r'\', '/') ==
                '/opt/fushi/lib/libonnxruntime.so.1',
          ).replaceAll(r'\', '/'),
          '/opt/fushi/lib/libonnxruntime.so.1',
        );
        expect(
          resolveLinuxOrtLibraryPath(
            environment: const <String, String>{},
            executablePath: '/opt/fushi/fushi',
            fileExists: (_) => false,
          ),
          'libonnxruntime.so.1',
        );
      },
    );
  });

  group('GpuDetection.isLowVramIntegratedDirectMlAdapter', () {
    test('专用显存 < 512 MiB 判为低显存核显，>= 512 MiB 或未知不判', () {
      final GpuDetection intelUhd = GpuDetection(
        cuda: _probe(),
        hasHardwareAdapter: true,
        adapterName: 'Intel(R) UHD Graphics',
        adapterDedicatedBytes: 128 * 1024 * 1024,
      );
      expect(intelUhd.isLowVramIntegratedDirectMlAdapter, isTrue);

      final GpuDetection discrete = GpuDetection(
        cuda: _probe(),
        hasHardwareAdapter: true,
        adapterName: 'AMD Radeon RX 6700 XT',
        adapterDedicatedBytes: 12 * 1024 * 1024 * 1024,
      );
      expect(discrete.isLowVramIntegratedDirectMlAdapter, isFalse);

      expect(_otherGpu.isLowVramIntegratedDirectMlAdapter, isFalse);
    });
  });

  group('shouldBackfillDirectMl', () {
    final GpuDetection igpu = GpuDetection(
      cuda: _probe(),
      hasHardwareAdapter: true,
      adapterName: 'Intel(R) UHD Graphics',
      adapterDedicatedBytes: 128 * 1024 * 1024,
    );
    final GpuDetection discrete = GpuDetection(
      cuda: _probe(),
      hasHardwareAdapter: true,
      adapterDedicatedBytes: 8 * 1024 * 1024 * 1024,
    );

    bool backfill(
      GpuDetection detection, {
      GpuRuntimePreference preference = GpuRuntimePreference.auto,
      bool speech = false,
      bool other = false,
    }) => shouldBackfillDirectMl(
      preference: preference,
      detection: detection,
      hasSpeechModel: speech,
      hasOtherGpuModel: other,
    );

    test('低显存核显只下过漫画超分模型：不自动补（DirectML 在那上面比 CPU 慢）', () {
      expect(backfill(igpu, other: true), isFalse);
      expect(backfill(discrete, other: true), isTrue);
    });

    test('下过语音模型的保持原样：有硬件显卡就补', () {
      expect(backfill(igpu, speech: true), isTrue);
      expect(backfill(igpu, speech: true, other: true), isTrue);
      expect(backfill(_noGpu, speech: true, other: true), isFalse);
    });

    test('什么模型都没有、关了 GPU、显式选了 CUDA：不补', () {
      expect(backfill(discrete), isFalse);
      for (final GpuRuntimePreference p in <GpuRuntimePreference>[
        GpuRuntimePreference.off,
        GpuRuntimePreference.cuda,
      ]) {
        expect(backfill(discrete, preference: p, speech: true), isFalse);
      }
    });
  });

  group('claimForNativeEngine', () {
    const ComputeOnnxRuntime cuda = ComputeOnnxRuntime(
      ortPath: 'ort.dll',
      gpuBackend: FfcUpscaleBackend.cuda,
    );

    test('CUDA 占位只取一次，拿到后一直持有', () {
      int acquired = 0;
      final NativeCudaLease lease = NativeCudaLease(() {
        acquired++;
        return true;
      });
      expect(claimForNativeEngine(cuda, lease: lease), same(cuda));
      expect(claimForNativeEngine(cuda, lease: lease), same(cuda));
      expect(acquired, 1);
    });

    test('DirectML / CPU 不占 CUDA', () {
      final NativeCudaLease lease = NativeCudaLease(
        () => fail('must not acquire a CUDA lease'),
      );
      for (final FfcUpscaleBackend? backend in <FfcUpscaleBackend?>[
        null,
        FfcUpscaleBackend.directMl,
      ]) {
        final ComputeOnnxRuntime runtime = ComputeOnnxRuntime(
          ortPath: 'ort.dll',
          gpuBackend: backend,
        );
        expect(claimForNativeEngine(runtime, lease: lease), same(runtime));
      }
    });

    test('占不到（没注册 / 重装失败）改走 CPU 并带原因；下次会再试', () {
      expect(
        claimForNativeEngine(
          cuda,
          lease: NativeCudaLease(() => false),
        ).cpuReason,
        GpuFallbackReason.runtimeError,
      );
      bool broken = true;
      final NativeCudaLease lease = NativeCudaLease(
        () => broken ? throw Exception('plugin reload failed') : true,
      );
      final ComputeOnnxRuntime refused = claimForNativeEngine(
        cuda,
        lease: lease,
      );
      expect(refused.gpuBackend, isNull);
      expect(refused.ortPath, 'ort.dll');
      expect(refused.cpuReason, GpuFallbackReason.runtimeError);
      expect(refused.detail, contains('plugin reload failed'));
      broken = false;
      expect(claimForNativeEngine(cuda, lease: lease), same(cuda));
    });
  });
}
