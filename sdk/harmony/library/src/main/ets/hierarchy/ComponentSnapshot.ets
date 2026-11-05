import { window, componentSnapshot } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { Context } from '@kit.AbilityKit';
import { drawing } from '@kit.ArkGraphics2D';
import { GetScreenshotResult } from '../transport/MessageTypes';
import { Facet } from '../Facet';

export class ComponentSnapshot {
  static captureWindowSync(context: Context): GetScreenshotResult | null {
    // window.snapshot is async — this attempts to get the last window and capture
    // For Phase 1, this returns null; actual async capture is handled at the
    // transport layer via a callback pattern
    return null;
  }

  static async captureWindow(context: Context): Promise<GetScreenshotResult> {
    try {
      const win = Facet.getMainWindow() ?? await window.getLastWindow(context);
      const pixelMap: image.PixelMap = await win.snapshot();
      const info = await pixelMap.getImageInfo();

      // 软键盘由输入法进程渲染,win.snapshot() 捕不到 → 键盘可见时在其区域画占位块(物理像素)。
      ComponentSnapshot.drawKeyboardPlaceholder(pixelMap, win);

      const packer = image.createImagePacker();
      const packOpts: image.PackingOption = { format: 'image/png', quality: 100 };
      const buf = await packer.packing(pixelMap, packOpts);
      const base64 = ComponentSnapshot.arrayBufferToBase64(buf);

      pixelMap.release();
      packer.release();

      const result: GetScreenshotResult = {
        base64: base64,
        width: info.size.width,
        height: info.size.height,
        format: 'png',
      };
      return result;
    } catch (e) {
      console.error(`FacetSDK: screenshot failed: ${e}`);
      const fallback: GetScreenshotResult = { base64: '', width: 0, height: 0, format: 'png' };
      return fallback;
    }
  }

  static async captureComponent(componentId: string): Promise<GetScreenshotResult> {
    try {
      const pixelMap: image.PixelMap = await componentSnapshot.get(componentId);
      const info = await pixelMap.getImageInfo();

      const packer = image.createImagePacker();
      const packOpts: image.PackingOption = { format: 'image/png', quality: 100 };
      const buf = await packer.packing(pixelMap, packOpts);
      const base64 = ComponentSnapshot.arrayBufferToBase64(buf);

      pixelMap.release();
      packer.release();

      const result: GetScreenshotResult = {
        base64: base64,
        width: info.size.width,
        height: info.size.height,
        format: 'png',
      };
      return result;
    } catch (e) {
      console.error(`FacetSDK: component snapshot failed: ${e}`);
      const fallback: GetScreenshotResult = { base64: '', width: 0, height: 0, format: 'png' };
      return fallback;
    }
  }

  /**
   * 键盘可见时在快照 PixelMap 的键盘区域画纯色占位块 + 文字(无键格,防 vision 误判)。
   * 坐标为物理像素(avoidArea bottomRect 直接用,与 pixelMap 同空间)。防御式:失败则跳过。
   */
  private static drawKeyboardPlaceholder(pixelMap: image.PixelMap, win: window.Window): void {
    try {
      const avoid = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_KEYBOARD);
      const b = avoid.bottomRect;
      if (!b || b.height <= 0) {
        return;
      }
      const left = b.left;
      const top = b.top;
      const right = b.left + b.width;
      const bottom = b.top + b.height;
      const canvas = new drawing.Canvas(pixelMap);

      const fill = new drawing.Brush();
      fill.setColor(255, 0x2B, 0x2E, 0x33);
      canvas.attachBrush(fill);
      canvas.drawRect(left, top, right, bottom);
      canvas.detachBrush();

      const font = new drawing.Font();
      font.setSize(42);
      const text = '⌨ 软键盘 keyboard';
      const textWidth = font.measureText(text, drawing.TextEncoding.TEXT_ENCODING_UTF8);
      const blob = drawing.TextBlob.makeFromString(text, font, drawing.TextEncoding.TEXT_ENCODING_UTF8);
      const textBrush = new drawing.Brush();
      textBrush.setColor(255, 0xC8, 0xCC, 0xD2);
      canvas.attachBrush(textBrush);
      canvas.drawTextBlob(blob, (left + right) / 2 - textWidth / 2, (top + bottom) / 2 + 14);
      canvas.detachBrush();
    } catch (e) {
      console.warn(`FacetSDK: keyboard placeholder draw failed: ${e}`);
    }
  }

  private static arrayBufferToBase64(buffer: ArrayBuffer): string {
    const bytes = new Uint8Array(buffer);
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    let result = '';

    for (let i = 0; i < bytes.length; i += 3) {
      const b0 = bytes[i];
      const b1 = i + 1 < bytes.length ? bytes[i + 1] : 0;
      const b2 = i + 2 < bytes.length ? bytes[i + 2] : 0;

      result += chars.charAt(b0 >> 2);
      result += chars.charAt(((b0 & 3) << 4) | (b1 >> 4));
      result += (i + 1 < bytes.length) ? chars.charAt(((b1 & 0xf) << 2) | (b2 >> 6)) : '=';
      result += (i + 2 < bytes.length) ? chars.charAt(b2 & 0x3f) : '=';
    }

    return result;
  }
}
