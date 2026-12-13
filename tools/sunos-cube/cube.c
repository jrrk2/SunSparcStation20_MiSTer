/* SPDX-License-Identifier: GPL-2.0-or-later
 *
 * cube: a shaded colour cube turning on the frame buffer, for SunOS 4
 * (pixrect). Our own program, after the idea of Sun's old colour demos.
 *
 *   cc -O -o cube cube.c -lpixrect -lm
 *   ./cube [device]          (default /dev/fb; interrupt to stop)
 *
 * K&R C: SunOS 4's bundled compiler takes nothing newer.
 */
#include <stdio.h>
#include <signal.h>
#include <math.h>
#include <pixrect/pixrect_hs.h>

#define SZ   480                /* the square that is drawn, pixels */
#define NSH  40                 /* shades of each face's colour */
#define DIST 4.0                /* the eye's distance from the centre */

static double vert[8][3] = {
    {-1.,-1.,-1.}, { 1.,-1.,-1.}, { 1., 1.,-1.}, {-1., 1.,-1.},
    {-1.,-1., 1.}, { 1.,-1., 1.}, { 1., 1., 1.}, {-1., 1., 1.}
};
static int face[6][4] = {
    {0,3,2,1}, {4,5,6,7}, {0,1,5,4}, {2,3,7,6}, {1,2,6,5}, {0,4,7,3}
};
static double norm[6][3] = {
    {0.,0.,-1.}, {0.,0.,1.}, {0.,-1.,0.}, {0.,1.,0.}, {1.,0.,0.}, {-1.,0.,0.}
};
static int hue[6][3] = {
    {255,40,40}, {40,220,60}, {60,90,255}, {255,220,40}, {40,220,230}, {230,60,230}
};
static double light[3] = { -0.40, -0.50, -0.77 };

static int stop;

static void
onint()
{
    stop = 1;
}

/* p turned by the three angles into q */
static void
turn(p, q, sa, ca, sb, cb, sc, cc)
    double *p, *q;
    double sa, ca, sb, cb, sc, cc;
{
    double x, y, z, t;

    x = p[0]; y = p[1]; z = p[2];
    t = y * ca - z * sa; z = y * sa + z * ca; y = t;    /* about x */
    t = x * cb + z * sb; z = -x * sb + z * cb; x = t;   /* about y */
    t = x * cc - y * sc; y = x * sc + y * cc; x = t;    /* about z */
    q[0] = x; q[1] = y; q[2] = z;
}

main(argc, argv)
    int argc;
    char **argv;
{
    struct pixrect *scr, *buf;
    unsigned char r[256], g[256], b[256];
    struct pr_pos pts[4];
    double tv[8][3], tn[3];
    double a, bb, c, sa, ca, sb, cb, sc, cc, k, s;
    int npts, f, i, sh, x0, y0;
    char *dev;

    dev = argc > 1 ? argv[1] : "/dev/fb";
    scr = pr_open(dev);
    if (scr == (struct pixrect *)0) {
        fprintf(stderr, "cube: cannot open %s\n", dev);
        exit(1);
    }
    if (scr->pr_depth < 8) {
        fprintf(stderr, "cube: %s is %d bits deep, 8 are needed\n", dev, scr->pr_depth);
        exit(1);
    }
    buf = mem_create(SZ, SZ, scr->pr_depth);
    if (buf == (struct pixrect *)0) {
        fprintf(stderr, "cube: no memory for the picture\n");
        exit(1);
    }

    /* the colours: 0 black, then NSH shades of each face, 255 white */
    for (i = 0; i < 256; i++)
        r[i] = g[i] = b[i] = 0;
    for (f = 0; f < 6; f++)
        for (sh = 0; sh < NSH; sh++) {
            i = 1 + f * NSH + sh;
            r[i] = hue[f][0] * (sh + 1) / NSH;
            g[i] = hue[f][1] * (sh + 1) / NSH;
            b[i] = hue[f][2] * (sh + 1) / NSH;
        }
    r[255] = g[255] = b[255] = 255;
    pr_putcolormap(scr, 0, 256, r, g, b);

    pr_rop(scr, 0, 0, scr->pr_size.x, scr->pr_size.y, PIX_CLR, (struct pixrect *)0, 0, 0);
    x0 = (scr->pr_size.x - SZ) / 2;
    y0 = (scr->pr_size.y - SZ) / 2;
    signal(SIGINT, onint);
    signal(SIGTERM, onint);

    a = bb = c = 0.0;
    npts = 4;
    while (!stop) {
        sa = sin(a); ca = cos(a);
        sb = sin(bb); cb = cos(bb);
        sc = sin(c); cc = cos(c);
        for (i = 0; i < 8; i++)
            turn(vert[i], tv[i], sa, ca, sb, cb, sc, cc);

        pr_rop(buf, 0, 0, SZ, SZ, PIX_CLR, (struct pixrect *)0, 0, 0);
        for (f = 0; f < 6; f++) {
            turn(norm[f], tn, sa, ca, sb, cb, sc, cc);
            if (1.0 + tn[2] * DIST >= 0.0)      /* faces away from the eye */
                continue;
            s = tn[0] * light[0] + tn[1] * light[1] + tn[2] * light[2];
            if (s < 0.0)
                s = 0.0;
            sh = (int)((0.25 + 0.75 * s) * (NSH - 1) + 0.5);
            if (sh > NSH - 1)
                sh = NSH - 1;
            for (i = 0; i < 4; i++) {
                k = (SZ * 0.36) * DIST / (tv[face[f][i]][2] + DIST);
                pts[i].x = SZ / 2 + (int)(tv[face[f][i]][0] * k);
                pts[i].y = SZ / 2 + (int)(tv[face[f][i]][1] * k);
            }
            pr_polygon_2(buf, 0, 0, 1, &npts, pts,
                         PIX_SRC | PIX_COLOR(1 + f * NSH + sh), (struct pixrect *)0, 0, 0);
        }
        pr_rop(scr, x0, y0, SZ, SZ, PIX_SRC, buf, 0, 0);

        a += 0.031; bb += 0.043; c += 0.017;
    }
    pr_rop(scr, 0, 0, scr->pr_size.x, scr->pr_size.y, PIX_CLR, (struct pixrect *)0, 0, 0);
    pr_close(scr);
    exit(0);
}
