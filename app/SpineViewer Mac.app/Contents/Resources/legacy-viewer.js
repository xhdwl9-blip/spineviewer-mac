class LegacyViewer {
    constructor(container, payload, send) {
        this.send = send;
        this.token = payload.legacyToken;
        this.defaultPma = payload.premultipliedAlpha;
        this.pma = this.defaultPma;
        this.animation = payload.legacy.animations[0] ?? '';
        this.skin = payload.legacy.skins.includes('default') ? 'default' : payload.legacy.skins[0] ?? '';
        this.speed = 1;
        this.time = 0;
        this.paused = false;
        this.bones = false;
        this.background = [0, 0, 0, 0];
        this.textures = new Map();
        this.canvas = document.createElement('canvas');
        this.canvas.style.cssText = 'display:block;width:100%;height:100%';
        container.replaceChildren(this.canvas);
        this.gl = this.canvas.getContext('webgl', {alpha: true, preserveDrawingBuffer: true});
        if (!this.gl) throw Error('无法启动 WebGL');

        const gl = this.gl;
        const program = gl.createProgram();
        for (const [type, source] of [
            [gl.VERTEX_SHADER, `
                attribute vec2 position;
                attribute vec2 texCoord;
                uniform vec2 center;
                uniform vec2 scale;
                varying vec2 uv;
                void main() {
                    uv = texCoord;
                    gl_Position = vec4((position - center) * scale, 0.0, 1.0);
                }`],
            [gl.FRAGMENT_SHADER, `
                precision mediump float;
                uniform sampler2D image;
                uniform vec4 light;
                uniform vec3 dark;
                uniform bool pma;
                varying vec2 uv;
                void main() {
                    vec4 sampleColor = texture2D(image, uv);
                    vec3 rgb = sampleColor.rgb * light.rgb;
                    if (pma) {
                        rgb = (rgb + (sampleColor.a - sampleColor.rgb) * dark) * light.a;
                    } else {
                        rgb += (1.0 - sampleColor.rgb) * dark;
                    }
                    gl_FragColor = vec4(rgb, sampleColor.a * light.a);
                }`]
        ]) {
            const shader = gl.createShader(type);
            gl.shaderSource(shader, source);
            gl.compileShader(shader);
            if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw Error(gl.getShaderInfoLog(shader));
            gl.attachShader(program, shader);
            gl.deleteShader(shader);
        }
        gl.linkProgram(program);
        if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw Error(gl.getProgramInfoLog(program));
        gl.useProgram(program);
        this.position = gl.getAttribLocation(program, 'position');
        this.uv = gl.getAttribLocation(program, 'texCoord');
        for (const name of ['center','scale','light','dark','pma']) this[name + 'Uniform'] = gl.getUniformLocation(program, name);
        this.vertices = gl.createBuffer();
        this.uvs = gl.createBuffer();
        this.indices = gl.createBuffer();
        gl.enableVertexAttribArray(this.position);
        gl.enableVertexAttribArray(this.uv);
        gl.enable(gl.BLEND);
        this.white = this.texture();
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([255,255,255,255]));
    }

    texture() {
        const gl = this.gl;
        const texture = gl.createTexture();
        gl.bindTexture(gl.TEXTURE_2D, texture);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
        return texture;
    }

    async start(payload) {
        await Promise.all(Object.entries(payload.raw).map(async ([name, source]) => {
            const image = new Image();
            await new Promise((resolve, reject) => {
                image.onload = resolve;
                image.onerror = () => reject(Error('无法解码贴图 ' + name));
                image.src = source;
            });
            const gl = this.gl;
            const texture = this.texture();
            gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
            gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, image);
            this.textures.set(name, texture);
        }));
        this.frame = await this.requestFrame();
        this.draw(this.frame);
        this.send({
            status: '已打开 ' + payload.name + ' · Spine ' + payload.version,
            metadata: {...payload.legacy, animation: this.animation, skin: this.skin}
        });
        const tick = async now => {
            try {
                const elapsed = Math.min(0.1, (now - (this.lastTick ?? now)) / 1000);
                this.lastTick = now;
                if (!this.paused) this.time += elapsed * this.speed;
                if (!this.paused || this.needsFrame || !this.frame) {
                    this.needsFrame = false;
                    this.frame = await this.requestFrame();
                }
                this.draw(this.frame);
                requestAnimationFrame(tick);
            } catch (error) {
                if (String(error.message || error).includes('没有打开旧版骨骼')) return;
                this.send({status: '加载失败：' + (error.message || error)});
            }
        };
        requestAnimationFrame(tick);
    }

    requestFrame() {
        return window.webkit.messageHandlers.legacyFrame.postMessage({
            animation: this.animation, skin: this.skin, time: this.time, bones: this.bones, token: this.token
        });
    }

    bindAttribute(buffer, location, values) {
        const gl = this.gl;
        gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
        gl.bufferData(gl.ARRAY_BUFFER, Float32Array.from(values), gl.STREAM_DRAW);
        gl.vertexAttribPointer(location, 2, gl.FLOAT, false, 0, 0);
    }

    draw(frame) {
        const gl = this.gl, canvas = this.canvas;
        const width = Math.max(1, Math.round(canvas.clientWidth * devicePixelRatio));
        const height = Math.max(1, Math.round(canvas.clientHeight * devicePixelRatio));
        if (canvas.width !== width || canvas.height !== height) {
            canvas.width = width;
            canvas.height = height;
        }
        gl.viewport(0, 0, width, height);
        gl.clearColor(...this.background);
        gl.clear(gl.COLOR_BUFFER_BIT);
        if (!this.bounds && frame.meshes.length > 0) {
            let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
            for (const [, , , , vertices] of frame.meshes) {
                for (let i = 0; i < vertices.length; i += 2) {
                    x0 = Math.min(vertices[i], x0);
                    y0 = Math.min(vertices[i+1], y0);
                    x1 = Math.max(vertices[i], x1);
                    y1 = Math.max(vertices[i+1], y1);
                }
            }
            if (x1 > x0 && y1 > y0) this.bounds = [x0, y0, x1, y1];
        }
        const [x0, y0, x1, y1] = this.bounds ?? [-128,-128,128,128];
        const scale = this.view?.scale ?? 1;
        const zoom = Math.min(width / (x1-x0), height / (y1-y0)) * 1.65 * scale;
        const x = (this.view?.x ?? 0) / Math.max(1, canvas.clientWidth);
        const y = (this.view?.y ?? 0) / Math.max(1, canvas.clientHeight);
        gl.uniform2f(this.centerUniform, (x0+x1)/2 - x * 2 * width/zoom, (y0+y1)/2 + y * 2 * height/zoom);
        gl.uniform2f(this.scaleUniform, zoom/width, zoom/height);
        gl.uniform1i(this.pmaUniform, this.pma ? 1 : 0);
        for (const [name, blend, rgba, dark, vertices, uvs, indices] of frame.meshes) {
            const texture = this.textures.get(name);
            if (!texture) continue;
            const source = this.pma ? gl.ONE : gl.SRC_ALPHA;
            const modes = [
                [source, gl.ONE_MINUS_SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA],
                [source, gl.ONE, gl.ONE],
                [gl.DST_COLOR, gl.ONE_MINUS_SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA],
                [gl.ONE, gl.ONE_MINUS_SRC_COLOR, gl.ONE_MINUS_SRC_ALPHA]
            ];
            const [src, dst, dstAlpha] = modes[blend] ?? modes[0];
            gl.blendFuncSeparate(src, dst, gl.ONE, dstAlpha);
            gl.bindTexture(gl.TEXTURE_2D, texture);
            gl.uniform4fv(this.lightUniform, rgba);
            gl.uniform3fv(this.darkUniform, dark);
            this.bindAttribute(this.vertices, this.position, vertices);
            this.bindAttribute(this.uvs, this.uv, uvs);
            gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, this.indices);
            if (vertices.length / 2 > 65535) throw Error('单个网格超过 WebGL 预览的顶点上限');
            gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, Uint16Array.from(indices), gl.STREAM_DRAW);
            gl.drawElements(gl.TRIANGLES, indices.length, gl.UNSIGNED_SHORT, 0);
        }
        if (this.bones && frame.bones?.length) {
            const lines = frame.bones.flat();
            gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
            gl.bindTexture(gl.TEXTURE_2D, this.white);
            gl.uniform4f(this.lightUniform, 0.23, 1, 0.52, 1);
            gl.uniform3f(this.darkUniform, 0, 0, 0);
            this.bindAttribute(this.vertices, this.position, lines);
            this.bindAttribute(this.uvs, this.uv, new Float32Array(lines.length));
            gl.drawArrays(gl.LINES, 0, lines.length / 2);
        }
    }

    action({action, value}) {
        switch (action) {
            case 'animation':
                this.animation = value;
                this.time = 0;
                this.bounds = null;
                break;
            case 'skin':
                this.skin = value;
                this.bounds = null;
                break;
            case 'speed': this.speed = Number(value); break;
            case 'toggle':
                this.paused = !this.paused;
                this.send({paused: this.paused});
                break;
            case 'background':
                this.background = value.slice(1).match(/../g).map(component => parseInt(component, 16) / 255);
                break;
            case 'alpha': this.pma = value === 'pma' || (value === 'auto' && this.defaultPma); break;
            case 'bones': this.bones = Boolean(value); break;
            case 'export': this.send({png: this.canvas.toDataURL('image/png')}); break;
        }
        this.needsFrame = true;
    }
}
