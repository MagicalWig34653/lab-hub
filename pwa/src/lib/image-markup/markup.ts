// Cutting and marking a picture, without any framework: what was drawn is kept as a list, and `finish` makes one new picture from it. What was cut off
// or painted over is not in that picture any more, and a new picture carries nothing of the old file (place, camera, name). This folder uses nothing
// else of the app, so that other apps can take it over.

export interface Point {
	x: number;
	y: number;
}
export interface Box {
	x: number;
	y: number;
	width: number;
	height: number;
}
export type Mark =
	| { kind: 'frame'; from: Point; to: Point }
	| { kind: 'cover'; from: Point; to: Point }
	| { kind: 'arrow'; from: Point; to: Point }
	| { kind: 'line'; points: Point[] };
export type Tool = 'crop' | Mark['kind'];
/** Everything done to a picture, in its own pixels. `crop` is `null` for the whole picture. */
export interface Markup {
	marks: Mark[];
	crop: Box | null;
}

export const MARK_COLOR = '#d6002a';
const COVER_COLOR = '#111111';
/** The smallest cut-out side, in picture pixels. */
export const MIN_CROP = 24;

export const empty = (): Markup => ({ marks: [], crop: null });

/** The box between two corners, whichever way they were dragged, inside the picture. */
export function boxOf(from: Point, to: Point, width: number, height: number): Box {
	const at = (value: number, max: number) => Math.min(max, Math.max(0, Math.round(value)));
	const [left, right] = [at(from.x, width), at(to.x, width)].sort((a, b) => a - b);
	const [top, bottom] = [at(from.y, height), at(to.y, height)].sort((a, b) => a - b);
	return { x: left, y: top, width: right - left, height: bottom - top };
}

export type Corner = 'nw' | 'ne' | 'sw' | 'se';
export const CORNERS: Corner[] = ['nw', 'ne', 'sw', 'se'];

export function cornerPoint(box: Box, corner: Corner): Point {
	return { x: corner.endsWith('w') ? box.x : box.x + box.width, y: corner.startsWith('n') ? box.y : box.y + box.height };
}

/** Moves one corner; the opposite one stays, the cut-out never gets smaller than `MIN_CROP` and never leaves the picture. */
export function moveCorner(box: Box, corner: Corner, to: Point, width: number, height: number): Box {
	const clamp = (value: number, min: number, max: number) => Math.min(max, Math.max(min, Math.round(value)));
	const right = box.x + box.width;
	const bottom = box.y + box.height;
	const x = corner.endsWith('w') ? clamp(to.x, 0, right - MIN_CROP) : box.x;
	const y = corner.startsWith('n') ? clamp(to.y, 0, bottom - MIN_CROP) : box.y;
	return {
		x,
		y,
		width: (corner.endsWith('e') ? clamp(to.x, box.x + MIN_CROP, width) : right) - x,
		height: (corner.startsWith('s') ? clamp(to.y, box.y + MIN_CROP, height) : bottom) - y
	};
}

/** Whether a drawn mark is large enough to be meant. */
export function counts(mark: Mark): boolean {
	if (mark.kind === 'line') return mark.points.length > 1;
	return Math.hypot(mark.to.x - mark.from.x, mark.to.y - mark.from.y) >= 6;
}

/** Thickness of the marks, so that they look the same on a small and on a large picture. */
const pen = (width: number, height: number) => Math.max(3, Math.round(Math.max(width, height) / 260));

export function drawMark(to: CanvasRenderingContext2D, mark: Mark, width: number, height: number) {
	const thick = pen(width, height);
	if (mark.kind === 'cover') {
		const box = boxOf(mark.from, mark.to, width, height);
		to.fillStyle = COVER_COLOR;
		to.fillRect(box.x, box.y, box.width, box.height);
		// a rim inside, so that it also shows on a dark page
		const rim = Math.min(thick / 2, box.width / 2, box.height / 2);
		to.strokeStyle = '#8a8a8a';
		to.lineWidth = rim;
		to.strokeRect(box.x + rim / 2, box.y + rim / 2, box.width - rim, box.height - rim);
		return;
	}
	const path = new Path2D();
	if (mark.kind === 'frame') {
		const box = boxOf(mark.from, mark.to, width, height);
		path.rect(box.x, box.y, box.width, box.height);
	} else if (mark.kind === 'arrow') {
		const { from, to: tip } = mark;
		const angle = Math.atan2(tip.y - from.y, tip.x - from.x);
		const head = Math.min(thick * 6, Math.hypot(tip.x - from.x, tip.y - from.y) * 0.6);
		path.moveTo(from.x, from.y);
		path.lineTo(tip.x, tip.y);
		for (const side of [-1, 1]) {
			path.moveTo(tip.x, tip.y);
			path.lineTo(tip.x - head * Math.cos(angle + side * 0.5), tip.y - head * Math.sin(angle + side * 0.5));
		}
	} else {
		mark.points.forEach((p, i) => (i ? path.lineTo(p.x, p.y) : path.moveTo(p.x, p.y)));
	}
	to.lineCap = 'round';
	to.lineJoin = 'round';
	// A light edge keeps the red visible on every background.
	to.strokeStyle = '#ffffff';
	to.lineWidth = thick * 1.9;
	to.stroke(path);
	to.strokeStyle = MARK_COLOR;
	to.lineWidth = thick;
	to.stroke(path);
}

/** The picture with its marks, on a canvas of the same size. What is painted over comes last, nothing shines through or lies on top. */
export function paint(onto: HTMLCanvasElement, picture: CanvasImageSource, marks: Mark[]) {
	const to = onto.getContext('2d');
	if (!to) throw new Error('no canvas');
	to.clearRect(0, 0, onto.width, onto.height);
	to.drawImage(picture, 0, 0, onto.width, onto.height);
	for (const mark of [...marks.filter((m) => m.kind !== 'cover'), ...marks.filter((m) => m.kind === 'cover')]) drawMark(to, mark, onto.width, onto.height);
}

/** One new picture: the cut-out only, with the marks in it. Smaller steps until it is at most `maxBytes`. */
export async function finish(picture: HTMLCanvasElement, markup: Markup, maxBytes: number): Promise<Blob> {
	const whole = document.createElement('canvas');
	whole.width = picture.width;
	whole.height = picture.height;
	paint(whole, picture, markup.marks);
	const cut = markup.crop ?? { x: 0, y: 0, width: picture.width, height: picture.height };
	for (let scale = 1; scale > 0.1; scale *= 0.75) {
		const canvas = document.createElement('canvas');
		canvas.width = Math.max(1, Math.round(cut.width * scale));
		canvas.height = Math.max(1, Math.round(cut.height * scale));
		canvas.getContext('2d')?.drawImage(whole, cut.x, cut.y, cut.width, cut.height, 0, 0, canvas.width, canvas.height);
		const blob = await new Promise<Blob | null>((done) => canvas.toBlob(done, 'image/png'));
		if (blob && blob.size <= maxBytes) return blob;
		if (!blob) break;
	}
	throw new Error('no picture');
}

/** Opens a picture file the person chose or pasted, reduced to a size that every phone can handle. */
export async function openPicture(file: Blob, longest = 2400): Promise<HTMLCanvasElement> {
	const url = URL.createObjectURL(file);
	try {
		const image = new Image();
		image.src = url;
		await image.decode();
		const fit = Math.min(1, longest / Math.max(image.naturalWidth, image.naturalHeight));
		const canvas = document.createElement('canvas');
		canvas.width = Math.round(image.naturalWidth * fit);
		canvas.height = Math.round(image.naturalHeight * fit);
		if (!canvas.width || !canvas.height) throw new Error('empty picture');
		const to = canvas.getContext('2d');
		if (!to) throw new Error('no canvas');
		to.fillStyle = '#ffffff';
		to.fillRect(0, 0, canvas.width, canvas.height);
		to.drawImage(image, 0, 0, canvas.width, canvas.height);
		return canvas;
	} finally {
		URL.revokeObjectURL(url);
	}
}
