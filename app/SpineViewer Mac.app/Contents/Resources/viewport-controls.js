class ViewportControls {
    constructor(canvas, onChange) {
        this.canvas = canvas;
        this.onChange = onChange;
        this.scale = 1;
        this.x = 0;
        this.y = 0;
        canvas.classList.add('preview-canvas');
        canvas.tabIndex = 0;
        canvas.setAttribute('aria-label', '动画画布。滚轮缩放，拖动平移，双击或按 0 适应窗口。');

        canvas.addEventListener('wheel', event => {
            if (!event.deltaY) return;
            event.preventDefault();
            const rect = canvas.getBoundingClientRect();
            const units = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? rect.height : 1;
            const delta = Math.max(-200, Math.min(200, event.deltaY * units));
            this.zoom(Math.exp(-delta * 0.004), event.clientX - rect.left - rect.width / 2,
                event.clientY - rect.top - rect.height / 2);
        }, {passive: false});
        canvas.addEventListener('pointerdown', event => {
            if (event.button !== 0 || event.ctrlKey || this.drag) return;
            canvas.focus({preventScroll: true});
            canvas.setPointerCapture(event.pointerId);
            this.drag = {id: event.pointerId, x: event.clientX, y: event.clientY};
            canvas.classList.add('dragging');
        });
        canvas.addEventListener('pointermove', event => {
            if (this.drag?.id !== event.pointerId) return;
            this.x += event.clientX - this.drag.x;
            this.y += event.clientY - this.drag.y;
            this.drag.x = event.clientX;
            this.drag.y = event.clientY;
        });
        canvas.addEventListener('lostpointercapture', event => {
            if (this.drag?.id !== event.pointerId) return;
            this.drag = null;
            canvas.classList.remove('dragging');
        });
        canvas.addEventListener('dblclick', event => {
            if (event.button === 0) this.fit();
        });
        canvas.addEventListener('keydown', event => {
            if (event.metaKey || event.altKey || event.ctrlKey) return;
            const action = {'+': 'in', '=': 'in', '-': 'out', '0': 'fit'}[event.key];
            if (!action) return;
            event.preventDefault();
            this.action(action);
        });
        this.fit();
    }

    action(action) {
        if (action === 'fit') this.fit();
        if (action === 'in') this.zoom(1.25);
        if (action === 'out') this.zoom(1 / 1.25);
    }

    fit() {
        this.scale = 1;
        this.x = 0;
        this.y = 0;
        this.onChange(100);
    }

    zoom(multiplier, x = 0, y = 0) {
        const next = Math.max(0.1, Math.min(16, this.scale * multiplier));
        const ratio = next / this.scale;
        this.x = x + (this.x - x) * ratio;
        this.y = y + (this.y - y) * ratio;
        this.scale = next;
        this.onChange(Math.round(next * 100));
    }

    applyToCamera(camera) {
        const width = this.canvas.clientWidth;
        const height = this.canvas.clientHeight;
        if (!width || !height || !camera.zoom) return;
        camera.zoom /= this.scale;
        camera.position.x -= this.x * camera.viewportWidth * camera.zoom / width;
        camera.position.y += this.y * camera.viewportHeight * camera.zoom / height;
    }
}
