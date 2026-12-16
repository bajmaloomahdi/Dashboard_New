type Detector = (video: HTMLVideoElement) => Promise<string | undefined>;
type NativeDetector = {
    new (options: { formats: string[] }): { detect(video: HTMLVideoElement): Promise<{ rawValue: string }[]> };
    getSupportedFormats(): Promise<string[]>;
};

const productFormats = ['ean_13', 'ean_8', 'upc_a', 'upc_e', 'code_128', 'code_39', 'code_93', 'itf', 'codabar'];

export async function createBarcodeDetector(): Promise<Detector> {
    const Native = (window as Window & { BarcodeDetector?: NativeDetector }).BarcodeDetector;
    if (Native) {
        try {
            const supported = await Native.getSupportedFormats();
            const formats = productFormats.filter(format => supported.includes(format));
            if (formats.length) {
                const detector = new Native({ formats });
                return async video => (await detector.detect(video))[0]?.rawValue;
            }
        } catch {
            // Some browsers expose the native API without a usable detector.
        }
    }

    const { BrowserMultiFormatOneDReader } = await import('@zxing/browser');
    const reader = new BrowserMultiFormatOneDReader();
    const canvas = document.createElement('canvas');
    const context = canvas.getContext('2d', { willReadFrequently: true });
    if (!context) throw new Error('Canvas 2D is unavailable.');

    return async video => {
        if (!video.videoWidth || !video.videoHeight) return undefined;
        const scale = Math.min(1, 960 / Math.max(video.videoWidth, video.videoHeight));
        const width = Math.max(1, Math.round(video.videoWidth * scale));
        const height = Math.max(1, Math.round(video.videoHeight * scale));
        if (canvas.width !== width || canvas.height !== height) {
            canvas.width = width;
            canvas.height = height;
        }
        context.drawImage(video, 0, 0, width, height);
        return reader.decodeFromCanvas(canvas).getText();
    };
}
