// Subtle falling snow for the home page (December only; the server decides
// whether to render the canvas, see YscWeb.Holiday).
//
// Soft, slowly drifting flakes on a click-through canvas. White flakes with a
// faint blue halo read on both the dark hero video and the light member
// dashboard. Skips entirely for visitors who prefer reduced motion.

const MAX_FLAKES = 70;
const MIN_FLAKES = 24;

const SnowFall = {
  mounted() {
    const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
    if (reduceMotion.matches) return;

    this.canvas = this.el;
    this.ctx = this.canvas.getContext("2d");
    if (!this.ctx) return;

    this.flakes = [];
    this.running = false;
    this.lastTime = 0;
    this.time = 0;

    this.onResize = () => this.resize();
    this.onVisibility = () => {
      if (document.hidden) {
        this.stop();
      } else {
        this.start();
      }
    };

    this.resize();
    window.addEventListener("resize", this.onResize);
    document.addEventListener("visibilitychange", this.onVisibility);
    this.start();
  },

  destroyed() {
    this.stop();
    window.removeEventListener("resize", this.onResize);
    document.removeEventListener("visibilitychange", this.onVisibility);
  },

  resize() {
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    this.width = window.innerWidth;
    this.height = window.innerHeight;
    this.canvas.width = Math.round(this.width * dpr);
    this.canvas.height = Math.round(this.height * dpr);
    this.ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

    // Fewer flakes on small screens so it stays subtle.
    const target = Math.round(
      Math.min(MAX_FLAKES, Math.max(MIN_FLAKES, this.width / 22)),
    );
    while (this.flakes.length < target) this.flakes.push(this.newFlake(true));
    if (this.flakes.length > target) this.flakes.length = target;
  },

  newFlake(randomY) {
    // depth 0 (far: small, slow, faint) .. 1 (near: bigger, faster, brighter)
    const depth = Math.random();
    return {
      x: Math.random() * this.width,
      y: randomY ? Math.random() * this.height : -10,
      radius: 1 + depth * 2.4,
      speed: 14 + depth * 30,
      drift: 6 + Math.random() * 14,
      phase: Math.random() * Math.PI * 2,
      sway: 0.4 + Math.random() * 0.8,
      alpha: 0.35 + depth * 0.5,
    };
  },

  start() {
    if (this.running) return;
    this.running = true;
    this.lastTime = 0;
    this.frame = requestAnimationFrame((t) => this.tick(t));
  },

  stop() {
    this.running = false;
    if (this.frame) cancelAnimationFrame(this.frame);
    this.frame = null;
  },

  tick(now) {
    if (!this.running) return;

    // Clamp dt so a backgrounded tab doesn't teleport the flakes.
    const dt = this.lastTime ? Math.min((now - this.lastTime) / 1000, 0.05) : 0;
    this.lastTime = now;
    this.time += dt;

    const ctx = this.ctx;
    ctx.clearRect(0, 0, this.width, this.height);

    for (const f of this.flakes) {
      f.y += f.speed * dt;
      f.x += Math.sin(this.time * f.sway + f.phase) * f.drift * dt;

      if (f.y - f.radius > this.height) {
        Object.assign(f, this.newFlake(false), { x: Math.random() * this.width });
      }
      if (f.x < -10) f.x = this.width + 10;
      if (f.x > this.width + 10) f.x = -10;

      ctx.beginPath();
      ctx.arc(f.x, f.y, f.radius, 0, Math.PI * 2);
      ctx.fillStyle = `rgba(255, 255, 255, ${f.alpha})`;
      ctx.shadowColor = "rgba(96, 140, 190, 0.55)";
      ctx.shadowBlur = 3;
      ctx.fill();
    }

    this.frame = requestAnimationFrame((t) => this.tick(t));
  },
};

export default SnowFall;
