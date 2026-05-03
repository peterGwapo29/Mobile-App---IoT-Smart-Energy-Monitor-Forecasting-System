class ArimaService {
  List<double> difference(List<double> series, int d) {
    var out = List<double>.from(series);
    for (var i = 0; i < d; i++) {
      if (out.length < 2) return out;
      out = List<double>.generate(out.length - 1, (j) => out[j + 1] - out[j]);
    }
    return out;
  }

  List<double> fitAR2(List<double> y) {
    if (y.length < 3) return const [0.6, 0.2];
    final mean = y.reduce((a, b) => a + b) / y.length;
    final z = y.map((e) => e - mean).toList();
    double acov(int lag) {
      var sum = 0.0;
      for (var i = lag; i < z.length; i++) {
        sum += z[i] * z[i - lag];
      }
      return sum / z.length;
    }

    final r0 = acov(0);
    if (r0 == 0) return const [0.6, 0.2];
    final r1 = acov(1);
    final r2 = acov(2);
    final det = (r0 * r0) - (r1 * r1);
    if (det.abs() < 1e-8) return const [0.6, 0.2];
    final phi1 = ((r0 * r1) - (r1 * r2)) / det;
    final phi2 = ((r0 * r2) - (r1 * r1)) / det;
    return [phi1, phi2];
  }

  List<double> forecast(List<double> history, int h) {
    if (history.isEmpty) return List<double>.filled(h, 0);
    if (history.length < 3) return List<double>.filled(h, history.last);
    final diff = difference(history, 1);
    final phi = fitAR2(diff);
    final outDiff = <double>[];
    final seq = List<double>.from(diff);
    var err1 = 0.0; // simple MA(1) term
    for (var i = 0; i < h; i++) {
      final n = (phi[0] * seq[seq.length - 1]) + (phi[1] * seq[seq.length - 2]) + 0.15 * err1;
      err1 = n - seq.last;
      seq.add(n);
      outDiff.add(n);
    }
    var level = history.last;
    return outDiff.map((d) {
      level += d;
      return level < 0 ? 0.0 : level;
    }).toList();
  }
}
