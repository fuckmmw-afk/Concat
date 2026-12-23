// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah
// SPDX-FileCopyrightText: 2026 the iOS fork's contributors

//! The preview on an iPhone: the monitor's texture drawn straight onto the
//! `CAMetalLayer` of the app's preview view. The Android target's shape
//! without its ladder: every iPhone has Metal, so a device that is lost is
//! made again on the same layer rather than given up for a slower one.

use std::ffi::c_void;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::Instant;

use concat_host::preview::Monitor;

use super::{Doc, Drawn, fit, spec};

struct Device {
    instance: wgpu::Instance,
    adapter: wgpu::Adapter,
    device: wgpu::Device,
    queue: wgpu::Queue,
    monitor: Monitor,
    /// Set when the driver says the device is gone.
    lost: Arc<AtomicBool>,
}

/// Draws that failed in a row before the device is given up on.
const FAILURES: u32 = 3;

/// Kept between attaches: a view laid out again, or the app back from the
/// background, gets a new surface and not a new GPU.
static KEPT: std::sync::Mutex<Option<Device>> = std::sync::Mutex::new(None);

pub struct Target {
    gpu: Device,
    failures: u32,
    layer: u64,
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
    pipeline: wgpu::RenderPipeline,
    layout: wgpu::BindGroupLayout,
    sampler: wgpu::Sampler,
    described: String,
}

const BLIT: &str = r#"
@group(0) @binding(0) var picture: texture_2d<f32>;
@group(0) @binding(1) var linear_sampler: sampler;
struct Out { @builtin(position) position: vec4<f32>, @location(0) uv: vec2<f32> };
@vertex fn vs(@builtin(vertex_index) index: u32) -> Out {
var corners = array<vec2<f32>, 3>(vec2(-1.0, -1.0), vec2(3.0, -1.0), vec2(-1.0, 3.0));
let at = corners[index];
var out: Out;
out.position = vec4(at, 0.0, 1.0);
out.uv = vec2((at.x + 1.0) * 0.5, 1.0 - (at.y + 1.0) * 0.5);
return out;
}
@fragment fn fs_plain(in: Out) -> @location(0) vec4<f32> {
return textureSample(picture, linear_sampler, in.uv);
}
// An sRGB surface encodes on write; the picture is encoded already.
@fragment fn fs_linear(in: Out) -> @location(0) vec4<f32> {
let c = textureSample(picture, linear_sampler, in.uv);
return vec4(pow(c.rgb, vec3(2.2)), c.a);
}
"#;

impl Target {
    /// Draws on `layer`, the address of a `CAMetalLayer` the app keeps
    /// alive until it detaches.
    pub fn attach(layer: u64, width: u32, height: u32, _mode: &str) -> Result<Target, String> {
        if layer == 0 {
            return Err("no layer".to_owned());
        }
        let kept = KEPT
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take();
        let instance = match &kept {
            Some(kept) => kept.instance.clone(),
            None => wgpu::Instance::new(wgpu::InstanceDescriptor {
                backends: wgpu::Backends::METAL,
                ..wgpu::InstanceDescriptor::new_without_display_handle()
            }),
        };
        // SAFETY: the app hands over its view's live CAMetalLayer and lets
        // it go only after `detach` has returned; wgpu retains it besides.
        let surface = unsafe {
            instance.create_surface_unsafe(wgpu::SurfaceTargetUnsafe::CoreAnimationLayer(
                layer as *mut c_void,
            ))
        }
        .map_err(|error| format!("no Metal surface: {error}"))?;
        let gpu = match kept {
            Some(kept) => kept,
            None => Device::open(instance, &surface)?,
        };
        let info = gpu.adapter.get_info();
        let capabilities = surface.get_capabilities(&gpu.adapter);
        let format = capabilities
            .formats
            .iter()
            .copied()
            .find(|format| !format.is_srgb())
            .or_else(|| capabilities.formats.first().copied())
            .ok_or_else(|| "the surface offers no format".to_owned())?;
        let mut config = surface
            .get_default_config(&gpu.adapter, width.max(1), height.max(1))
            .ok_or_else(|| "the adapter cannot draw on this surface".to_owned())?;
        config.format = format;
        config.present_mode = wgpu::PresentMode::Fifo;
        surface.configure(&gpu.device, &config);

        let device = &gpu.device;
        let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("spike blit"),
            source: wgpu::ShaderSource::Wgsl(BLIT.into()),
        });
        let layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("spike blit"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                    count: None,
                },
            ],
        });
        let pipeline_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("spike blit"),
            bind_group_layouts: &[Some(&layout)],
            immediate_size: 0,
        });
        let pipeline = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: Some("spike blit"),
            layout: Some(&pipeline_layout),
            vertex: wgpu::VertexState {
                module: &shader,
                entry_point: Some("vs"),
                compilation_options: Default::default(),
                buffers: &[],
            },
            fragment: Some(wgpu::FragmentState {
                module: &shader,
                entry_point: Some(if format.is_srgb() {
                    "fs_linear"
                } else {
                    "fs_plain"
                }),
                compilation_options: Default::default(),
                targets: &[Some(wgpu::ColorTargetState {
                    format,
                    blend: None,
                    write_mask: wgpu::ColorWrites::ALL,
                })],
            }),
            primitive: wgpu::PrimitiveState::default(),
            depth_stencil: None,
            multisample: wgpu::MultisampleState::default(),
            multiview_mask: None,
            cache: None,
        });
        let sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            label: Some("spike blit"),
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            ..Default::default()
        });
        let described = format!("gpu: {} ({:?}) {}x{}", info.name, format, width, height);
        log::info!("{described}");
        Ok(Target {
            gpu,
            failures: 0,
            layer,
            surface,
            config,
            pipeline,
            layout,
            sampler,
            described,
        })
    }

    pub fn describe(&self) -> String {
        self.described.clone()
    }

    pub fn monitor(&self) -> &Monitor {
        &self.gpu.monitor
    }

    /// Gives the surface up, keeping the device for the next one.
    pub fn release_surface(self) -> Option<()> {
        let Target { gpu, surface, .. } = self;
        drop(surface);
        if !gpu.lost.load(Ordering::Relaxed) {
            *KEPT.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(gpu);
        }
        Some(())
    }

    pub fn prefetch(&self, doc: &Doc, at: f64) {
        let size = fit(doc.size(), (self.config.width, self.config.height));
        self.gpu.monitor.prefetch(
            Arc::clone(&doc.clips),
            &doc.frame,
            spec(doc, at, size, true),
            8,
        );
    }

    fn broken(&self) -> bool {
        self.gpu.lost.load(Ordering::Relaxed) || self.failures >= FAILURES
    }

    pub fn draw(&mut self, doc: &Doc, at: f64, moving: bool) -> Drawn {
        let _ = self.gpu.device.poll(wgpu::PollType::Poll);
        if self.gpu.lost.load(Ordering::Relaxed) {
            return Err("the GPU device was lost".to_owned());
        }
        let size = fit(doc.size(), (self.config.width, self.config.height));
        let spec = spec(doc, at, size, moving);
        let started = Instant::now();
        let sources = self
            .gpu
            .monitor
            .frame_sources(Arc::clone(&doc.clips), &doc.frame, spec)?;
        let decoded = started.elapsed();
        let drawing = Instant::now();
        let drawn = self.blit(doc, &sources, spec);
        match &drawn {
            Ok(()) => self.failures = 0,
            Err(_) => self.failures += 1,
        }
        drawn.map(|()| (decoded, drawing.elapsed()))
    }

    /// Draws the frame `sources` make onto the surface.
    fn blit(
        &mut self,
        doc: &Doc,
        sources: &concat_export::PreviewSources,
        spec: concat_host::preview::FrameSpec,
    ) -> Result<(), String> {
        let texture = self.gpu.monitor.texture_of(sources, spec)?;
        let frame = match self.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(frame)
            | wgpu::CurrentSurfaceTexture::Suboptimal(frame) => frame,
            wgpu::CurrentSurfaceTexture::Outdated | wgpu::CurrentSurfaceTexture::Lost => {
                self.surface.configure(&self.gpu.device, &self.config);
                return Err("the surface was outdated; reconfigured".to_owned());
            }
            other => return Err(format!("no surface texture: {other:?}")),
        };
        let view = frame
            .texture
            .create_view(&wgpu::TextureViewDescriptor::default());
        let picture = texture.create_view(&wgpu::TextureViewDescriptor::default());
        let bind = self
            .gpu
            .device
            .create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("spike blit"),
                layout: &self.layout,
                entries: &[
                    wgpu::BindGroupEntry {
                        binding: 0,
                        resource: wgpu::BindingResource::TextureView(&picture),
                    },
                    wgpu::BindGroupEntry {
                        binding: 1,
                        resource: wgpu::BindingResource::Sampler(&self.sampler),
                    },
                ],
            });
        let mut encoder =
            self.gpu
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("spike blit"),
                });
        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("spike blit"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
                multiview_mask: None,
            });
            // Letterboxed: the frame's shape, centred in the surface.
            let (sw, sh) = (self.config.width as f32, self.config.height as f32);
            let (width, height) = doc.size();
            let aspect = width as f32 / height as f32;
            let (w, h) = if sw / sh > aspect {
                (sh * aspect, sh)
            } else {
                (sw, sw / aspect)
            };
            pass.set_viewport((sw - w) / 2.0, (sh - h) / 2.0, w, h, 0.0, 1.0);
            pass.set_pipeline(&self.pipeline);
            pass.set_bind_group(0, &bind, &[]);
            pass.draw(0..3, 0..1);
        }
        self.gpu.queue.submit([encoder.finish()]);
        self.gpu.queue.present(frame);
        Ok(())
    }
}

impl Device {
    fn open(instance: wgpu::Instance, surface: &wgpu::Surface<'_>) -> Result<Device, String> {
        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            compatible_surface: Some(surface),
            ..Default::default()
        }))
        .map_err(|error| format!("no Metal adapter: {error}"))?;
        let (device, queue) = pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
            label: Some("preview"),
            required_limits: adapter.limits(),
            memory_hints: concat_render::memory::hints(),
            ..Default::default()
        }))
        .map_err(|error| format!("no device: {error}"))?;
        // Counted, so the compositor fails a frame drawn under an error no
        // scope caught.
        let uncaught = Arc::new(AtomicU64::new(0));
        let counted = Arc::clone(&uncaught);
        device.on_uncaptured_error(Arc::new(move |error: wgpu::Error| {
            counted.fetch_add(1, Ordering::Relaxed);
            log::error!("the preview's GPU refused a drawing: {error}");
        }));
        let lost = Arc::new(AtomicBool::new(false));
        let noting = Arc::clone(&lost);
        device.set_device_lost_callback(move |reason, message| {
            log::error!("the preview's GPU device was lost ({reason:?}): {message}");
            noting.store(true, Ordering::Relaxed);
        });
        let monitor = Monitor::with_gpu_watching(
            device.clone(),
            queue.clone(),
            Arc::clone(&lost),
            uncaught,
        );
        Ok(Device {
            instance,
            adapter,
            device,
            queue,
            monitor,
            lost,
        })
    }
}

/// When the preview's device is gone or keeps failing, a new one on the
/// same layer; the renderer, said, when there was one to make.
pub fn recover(slot: &mut Option<Target>) -> Option<String> {
    if !slot.as_ref().is_some_and(Target::broken) {
        return None;
    }
    let old = slot.take()?;
    let (layer, width, height) = (old.layer, old.config.width, old.config.height);
    drop(old);
    match Target::attach(layer, width, height, "") {
        Ok(target) => {
            let described = target.describe();
            log::warn!("the preview's device was made again: {described}");
            *slot = Some(target);
            Some(described)
        }
        Err(error) => {
            log::error!("the preview's device could not be made again: {error}");
            None
        }
    }
}
