/**
 * The plate under the chosen entry of a segmented control or menu (catalogue motion "Marke gleitet"). One extra element
 * sits behind the entries and moves to whichever matches `selector`; layout.css draws it and drops the entry's own fill.
 */
export function glide(node: HTMLElement, selector: string) {
	const mark = document.createElement('span');
	mark.className = 'glide-mark';
	mark.setAttribute('aria-hidden', 'true');
	node.prepend(mark);
	node.dataset.glide = '';

	const place = () => {
		const target = node.querySelector<HTMLElement>(selector);
		const box = target?.getBoundingClientRect();
		if (!box?.width) {
			mark.style.width = '0px';
			mark.removeAttribute('data-placed');
			return;
		}
		const own = node.getBoundingClientRect();
		mark.style.width = `${box.width}px`;
		mark.style.height = `${box.height}px`;
		mark.style.transform = `translate(${box.left - own.left - node.clientLeft + node.scrollLeft}px, ${box.top - own.top - node.clientTop + node.scrollTop}px)`;
		// only now may it move: the first placement must not slide in from the corner
		requestAnimationFrame(() => mark.setAttribute('data-placed', ''));
	};

	// an entry can move without the container changing size (a label wrapping once the font arrives): watch the entries
	const sizes = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(place);
	const watch = () => {
		sizes?.observe(node);
		for (const el of node.querySelectorAll('*')) if (el !== mark) sizes?.observe(el);
	};
	const changes = new MutationObserver((records) => {
		if (records.some((r) => r.type === 'childList')) watch();
		place();
	});
	changes.observe(node, { subtree: true, childList: true, attributes: true, attributeFilter: ['aria-pressed', 'aria-checked', 'aria-current', 'hidden'] });
	watch();
	place();
	// an entry that unfolds is measured again where it comes to rest
	node.addEventListener('animationend', place);

	return {
		destroy() {
			changes.disconnect();
			sizes?.disconnect();
			node.removeEventListener('animationend', place);
			mark.remove();
		}
	};
}
