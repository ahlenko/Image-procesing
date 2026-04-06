import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:photo_view/photo_view.dart';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:image_gallery_saver_plus/image_gallery_saver_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'dart:convert';
import 'dart:math';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData(primarySwatch: Colors.blue, useMaterial3: true),
      home: const ImageProcessorScreen(),
    );
  }
}

class ImageProcessorScreen extends StatefulWidget {
  const ImageProcessorScreen({super.key});

  @override
  State<ImageProcessorScreen> createState() => _ImageProcessorScreenState();
}

class _ImageProcessorScreenState extends State<ImageProcessorScreen> {
  File? _originalImage;
  File? _processedImage;
  bool _isProcessing = false;
  bool _isSaving = false;
  final ImagePicker _picker = ImagePicker();

  String _measurementResult = '';
  final List<Map<String, dynamic>> _measurements = [];
  final List<Rect> _detectedSymbols = [];
  final List<String> _recognizedTexts = [];
  final PhotoViewController _photoController = PhotoViewController();
  double _photoScale = 1.0;
  Offset _photoPosition = Offset.zero;
  int? _hoveredIndex;

  // Параметри для налаштування (можна зробити регульованими через UI)
  double _sauvolaK = 0.2; // параметр k для методу Sauvola
  int _windowSize = 25; // розмір вікна для локальної обробки
  double _minAspectRatio = 0.2; // мінімальне співвідношення сторін
  double _maxAspectRatio = 2.5; // максимальне співвідношення сторін
  double _minSolidity = 0.3; // мінімальна твердість (solidity)
  double _maxSolidity = 1.0; // максимальна твердість

  @override
  void initState() {
    super.initState();
    _photoController.addIgnorableListener(() {
      final value = _photoController.value;
      setState(() {
        _photoScale = value.scale ?? 1.0;
        _photoPosition = value.position;
      });
    });
  }

  @override
  void dispose() {
    _photoController.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    try {
      final XFile? pickedFile = await _picker.pickImage(
        source: ImageSource.gallery,
      );

      if (pickedFile != null) {
        setState(() {
          _originalImage = File(pickedFile.path);
          _processedImage = null;
          _detectedSymbols.clear();
          _measurementResult = '';
        });
      }
    } catch (e) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Помилка завантаження: $e')));
    }
  }

  Future<void> _processImage() async {
    if (_originalImage == null) return;

    setState(() {
      _isProcessing = true;
    });

    try {
      final Uint8List imageBytes = await _originalImage!.readAsBytes();
      img.Image? originalImg = img.decodeImage(imageBytes);

      if (originalImg != null) {
        img.Image processedImg = _applyEnhancedProcessing(originalImg);

        final processedFile = await _saveImage(processedImg);

        setState(() {
          _processedImage = processedFile;
          _isProcessing = false;
        });
      }
    } catch (e) {
      setState(() {
        _isProcessing = false;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Помилка обробки: $e')));
    }
  }

  /// Покращений метод обробки зображення
  img.Image _applyEnhancedProcessing(img.Image input) {
    // 1) Перетворення в градації сірого
    img.Image gray = img.grayscale(input);

    // 2) CLAHE (вирівнювання контрасту) для покращення локального контрасту
    img.Image enhanced = _clahe(gray, clipLimit: 2.0, gridSize: 8);

    // 3) Розмиття для зменшення шуму (менший радіус для збереження деталей)
    img.Image blurred = img.gaussianBlur(enhanced, radius: 1);

    // 4) Покращена адаптивна бінаризація (Sauvola)
    img.Image binary = _sauvolaThreshold(
      blurred,
      windowSize: _windowSize,
      k: _sauvolaK,
    );

    // 5) Морфологічне відкриття (ерозія + дилатація) для видалення шуму
    img.Image opened = _morphologicalOpen(binary, kernelSize: 2);

    // 6) Морфологічне закриття для з'єднання розірваних частин
    img.Image closed = _morphologicalClose(opened, kernelSize: 3);

    return closed;
  }

  /// CLAHE (Contrast Limited Adaptive Histogram Equalization)
  img.Image _clahe(
    img.Image input, {
    double clipLimit = 2.0,
    int gridSize = 8,
  }) {
    final output = img.Image.from(input);
    final int width = input.width;
    final int height = input.height;

    // Розмір тайлу
    final int tileWidth = width ~/ gridSize;
    final int tileHeight = height ~/ gridSize;

    if (tileWidth < 8 || tileHeight < 8)
      return input; // Занадто мале зображення

    // Обчислення гістограм для кожного тайлу
    List<List<List<int>>> tileHistograms = [];

    for (int ty = 0; ty < gridSize; ty++) {
      for (int tx = 0; tx < gridSize; tx++) {
        List<int> hist = List.filled(256, 0);

        int startX = tx * tileWidth;
        int startY = ty * tileHeight;
        int endX = (tx == gridSize - 1) ? width : startX + tileWidth;
        int endY = (ty == gridSize - 1) ? height : startY + tileHeight;

        // Збір гістограми
        for (int y = startY; y < endY; y++) {
          for (int x = startX; x < endX; x++) {
            int val = input.getPixel(x, y).r.toInt();
            hist[val]++;
          }
        }

        // Обмеження контрасту (clipping)
        int clipLimitPixels = (clipLimit * (tileWidth * tileHeight) / 256)
            .round();
        int excess = 0;

        for (int i = 0; i < 256; i++) {
          if (hist[i] > clipLimitPixels) {
            excess += hist[i] - clipLimitPixels;
            hist[i] = clipLimitPixels;
          }
        }

        // Розподіл надлишку
        int addPerBin = excess ~/ 256;
        int remainder = excess % 256;

        for (int i = 0; i < 256; i++) {
          hist[i] += addPerBin;
        }
        for (int i = 0; i < remainder; i++) {
          hist[i]++;
        }

        // Обчислення CDF
        List<int> cdf = List.filled(256, 0);
        int sum = 0;
        for (int i = 0; i < 256; i++) {
          sum += hist[i];
          cdf[i] = sum;
        }

        // Нормалізація CDF
        int minCdf = cdf.firstWhere((v) => v > 0, orElse: () => 0);
        for (int i = 0; i < 256; i++) {
          if (cdf[i] > 0) {
            cdf[i] = ((cdf[i] - minCdf) * 255 / (sum - minCdf)).round();
          }
        }

        // Зберігаємо CDF для тайлу
        if (tileHistograms.length <= ty) {
          tileHistograms.add([]);
        }
        if (tileHistograms[ty].length <= tx) {
          tileHistograms[ty].add([]);
        }
        tileHistograms[ty][tx] = cdf;
      }
    }

    // Інтерполяція для кожного пікселя
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        int val = input.getPixel(x, y).r.toInt();

        // Визначення позиції в сітці тайлів
        double fx = (x / tileWidth).clamp(0.0, gridSize - 1.0);
        double fy = (y / tileHeight).clamp(0.0, gridSize - 1.0);

        int tx1 = fx.floor();
        int tx2 = (tx1 + 1).clamp(0, gridSize - 1);
        int ty1 = fy.floor();
        int ty2 = (ty1 + 1).clamp(0, gridSize - 1);

        double wx = fx - tx1;
        double wy = fy - ty1;

        // Білінійна інтерполяція між CDF чотирьох сусідніх тайлів
        int v11 = tileHistograms[ty1][tx1][val];
        int v12 = tileHistograms[ty1][tx2][val];
        int v21 = tileHistograms[ty2][tx1][val];
        int v22 = tileHistograms[ty2][tx2][val];

        double v1 = v11 * (1 - wx) + v12 * wx;
        double v2 = v21 * (1 - wx) + v22 * wx;
        int newVal = (v1 * (1 - wy) + v2 * wy).round();

        output.setPixelRgb(x, y, newVal, newVal, newVal);
      }
    }

    return output;
  }

  /// Адаптивна бінаризація методом Sauvola з використанням інтегральних зображень
  img.Image _sauvolaThreshold(
    img.Image input, {
    int windowSize = 25,
    double k = 0.2,
    double r = 128,
  }) {
    final width = input.width;
    final height = input.height;

    // Інтегральні зображення для суми та суми квадратів
    final integral = List.generate(
      height + 1,
      (_) => List.filled(width + 1, 0.0),
    );
    final integralSq = List.generate(
      height + 1,
      (_) => List.filled(width + 1, 0.0),
    );

    // Обчислення інтегральних зображень
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        final p = input.getPixel(x, y).r.toInt();
        integral[y + 1][x + 1] =
            p + integral[y][x + 1] + integral[y + 1][x] - integral[y][x];
        integralSq[y + 1][x + 1] =
            p * p +
            integralSq[y][x + 1] +
            integralSq[y + 1][x] -
            integralSq[y][x];
      }
    }

    final output = img.Image.from(input);
    final int half = windowSize ~/ 2;

    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        int x1 = max(0, x - half);
        int y1 = max(0, y - half);
        int x2 = min(width, x + half + 1);
        int y2 = min(height, y + half + 1);
        int count = (x2 - x1) * (y2 - y1);

        double sum =
            integral[y2][x2] -
            integral[y1][x2] -
            integral[y2][x1] +
            integral[y1][x1];
        double sqSum =
            integralSq[y2][x2] -
            integralSq[y1][x2] -
            integralSq[y2][x1] +
            integralSq[y1][x1];

        double mean = sum / count;
        double std = sqrt((sqSum - sum * sum / count) / count);

        double threshold = mean * (1 + k * ((std / r) - 1));
        int pixel = input.getPixel(x, y).r.toInt();

        int value = (pixel < threshold) ? 0 : 255;
        output.setPixelRgb(x, y, value, value, value);
      }
    }

    return output;
  }

  /// Морфологічне відкриття (ерозія + дилатація)
  img.Image _morphologicalOpen(img.Image input, {int kernelSize = 2}) {
    img.Image eroded = _erode(input, kernelSize: kernelSize);
    img.Image opened = _dilate(eroded, kernelSize: kernelSize);
    return opened;
  }

  /// Морфологічне закриття (дилатація + ерозія)
  img.Image _morphologicalClose(img.Image input, {int kernelSize = 3}) {
    img.Image dilated = _dilate(input, kernelSize: kernelSize);
    img.Image closed = _erode(dilated, kernelSize: kernelSize);
    return closed;
  }

  /// Операція дилатації (розширення)
  img.Image _dilate(img.Image input, {int kernelSize = 3}) {
    final output = img.Image.from(input);
    final int offset = kernelSize ~/ 2;

    for (int y = 0; y < input.height; y++) {
      for (int x = 0; x < input.width; x++) {
        int maxVal = 0;

        for (int ky = -offset; ky <= offset; ky++) {
          for (int kx = -offset; kx <= offset; kx++) {
            int nx = x + kx;
            int ny = y + ky;

            if (nx >= 0 && nx < input.width && ny >= 0 && ny < input.height) {
              int pixelVal = input.getPixel(nx, ny).r.toInt();
              if (pixelVal > maxVal) {
                maxVal = pixelVal;
              }
            }
          }
        }

        output.setPixelRgb(x, y, maxVal, maxVal, maxVal);
      }
    }

    return output;
  }

  /// Операція ерозії (звуження)
  img.Image _erode(img.Image input, {int kernelSize = 3}) {
    final output = img.Image.from(input);
    final int offset = kernelSize ~/ 2;

    for (int y = 0; y < input.height; y++) {
      for (int x = 0; x < input.width; x++) {
        int minVal = 255;

        for (int ky = -offset; ky <= offset; ky++) {
          for (int kx = -offset; kx <= offset; kx++) {
            int nx = x + kx;
            int ny = y + ky;

            if (nx >= 0 && nx < input.width && ny >= 0 && ny < input.height) {
              int pixelVal = input.getPixel(nx, ny).r.toInt();
              if (pixelVal < minVal) {
                minVal = pixelVal;
              }
            }
          }
        }

        output.setPixelRgb(x, y, minVal, minVal, minVal);
      }
    }

    return output;
  }

  /// Використання Google ML Kit для розпізнавання тексту та символів
  Future<void> _detectSymbols() async {
    if (_originalImage == null) return;

    try {
      final inputImage = InputImage.fromFile(_originalImage!);
      final textRecognizer = TextRecognizer(
        script: TextRecognitionScript.latin,
      );

      final RecognizedText recognizedText = await textRecognizer.processImage(
        inputImage,
      );

      final List<Rect> boxes = [];
      final List<String> words = [];

      for (final block in recognizedText.blocks) {
        for (final line in block.lines) {
          for (final element in line.elements) {
            boxes.add(element.boundingBox);
            words.add(element.text);
          }
        }
      }

      await textRecognizer.close();

      setState(() {
        _detectedSymbols
          ..clear()
          ..addAll(boxes);

        _recognizedTexts
          ..clear()
          ..addAll(words);

        _measurementResult =
            "Знайдено елементів тексту: ${boxes.length}\n${words.join(" ")}";
      });
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Помилка розпізнавання тексту: $e')),
      );
    }
  }

  /// Пошук зв'язних компонентів (8-зв'язність)
  Future<List<_Component>> _findConnectedComponents(img.Image image) async {
    final height = image.height;
    final width = image.width;
    final visited = List.generate(
      height,
      (_) => List<bool>.filled(width, false),
    );
    final List<_Component> components = [];

    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        if (visited[y][x]) continue;

        // Пропускаємо білі пікселі (фон)
        if (image.getPixel(x, y).r.toInt() > 128) continue;

        // BFS для пошуку компоненти
        final List<Point<int>> stack = [Point(x, y)];
        visited[y][x] = true;

        final List<Point<int>> pixels = [];
        int minX = x, maxX = x, minY = y, maxY = y;

        while (stack.isNotEmpty) {
          final p = stack.removeLast();
          pixels.add(p);

          minX = min(minX, p.x);
          maxX = max(maxX, p.x);
          minY = min(minY, p.y);
          maxY = max(maxY, p.y);

          // Перевірка 8 сусідів
          for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
              if (dx == 0 && dy == 0) continue;

              int nx = p.x + dx;
              int ny = p.y + dy;

              if (nx < 0 || ny < 0 || nx >= width || ny >= height) continue;
              if (visited[ny][nx]) continue;
              if (image.getPixel(nx, ny).r.toInt() > 128) continue;

              visited[ny][nx] = true;
              stack.add(Point(nx, ny));
            }
          }
        }

        // Створюємо компоненту
        components.add(
          _Component(
            bounds: Rect.fromLTRB(
              minX.toDouble(),
              minY.toDouble(),
              maxX.toDouble(),
              maxY.toDouble(),
            ),
            pixels: pixels,
            pixelCount: pixels.length,
          ),
        );
      }
    }

    return components;
  }

  /// Фільтрація компонентів за різними критеріями
  List<_Component> _filterComponents(
    List<_Component> components,
    int imageWidth,
    int imageHeight,
  ) {
    return components.where((comp) {
      final w = comp.bounds.width;
      final h = comp.bounds.height;
      final area = w * h;
      final pixelCount = comp.pixelCount;

      // Мінімальний розмір
      if (w < 5 || h < 8) return false;

      // Максимальний розмір (не більше 30% зображення)
      if (w > imageWidth * 0.3 || h > imageHeight * 0.3) return false;

      // Співвідношення сторін
      final aspectRatio = w / h;
      if (aspectRatio < _minAspectRatio || aspectRatio > _maxAspectRatio)
        return false;

      // Щільність заповнення
      final density = pixelCount / area;
      if (density < 0.15 || density > 0.95) return false;

      // Твердість (solidity) - відношення площі компонента до площі опуклої оболонки
      final solidity = _calculateSolidity(comp);
      if (solidity < _minSolidity || solidity > _maxSolidity) return false;

      return true;
    }).toList();
  }

  /// Обчислення твердості (solidity) компоненти
  double _calculateSolidity(_Component comp) {
    if (comp.pixels.isEmpty) return 0;

    // Знаходимо опуклу оболонку (спрощено - використовуємо bounding box)
    // Для точнішого результату можна реалізувати алгоритм Грехема
    final bounds = comp.bounds;
    final hullArea = bounds.width * bounds.height;

    return comp.pixelCount / hullArea;
  }

  /// Об'єднання близьких компонентів (для розірваних символів)
  List<_Component> _mergeComponents(List<_Component> components) {
    if (components.isEmpty) return components;

    // Сортуємо за положенням зверху вниз, зліва направо
    components.sort((a, b) {
      if ((a.bounds.top - b.bounds.top).abs() < a.bounds.height * 0.3) {
        return a.bounds.left.compareTo(b.bounds.left);
      }
      return a.bounds.top.compareTo(b.bounds.top);
    });

    List<_Component> merged = [];
    _Component? current;

    for (var comp in components) {
      if (current == null) {
        current = comp;
        continue;
      }

      // Перевіряємо, чи можна об'єднати
      final shouldMerge = _shouldMergeComponents(current, comp);

      if (shouldMerge) {
        // Об'єднуємо компоненти
        final newBounds = Rect.fromLTRB(
          min(current.bounds.left, comp.bounds.left),
          min(current.bounds.top, comp.bounds.top),
          max(current.bounds.right, comp.bounds.right),
          max(current.bounds.bottom, comp.bounds.bottom),
        );

        final newPixels = [...current.pixels, ...comp.pixels];

        current = _Component(
          bounds: newBounds,
          pixels: newPixels,
          pixelCount: current.pixelCount + comp.pixelCount,
        );
      } else {
        merged.add(current);
        current = comp;
      }
    }

    if (current != null) {
      merged.add(current);
    }

    return merged;
  }

  /// Перевірка, чи варто об'єднувати дві компоненти
  bool _shouldMergeComponents(_Component a, _Component b) {
    // Горизонтальна відстань між компонентами
    final horizontalDist = max(
      0,
      max(a.bounds.left, b.bounds.left) - min(a.bounds.right, b.bounds.right),
    );

    // Вертикальне перекриття
    final verticalOverlap =
        min(a.bounds.bottom, b.bounds.bottom) - max(a.bounds.top, b.bounds.top);

    // Середня висота
    final avgHeight = (a.bounds.height + b.bounds.height) / 2;

    // Умови для об'єднання:
    // 1. Відстань по горизонталі менша за половину висоти
    // 2. Є вертикальне перекриття або вони дуже близько по вертикалі
    // 3. Висоти подібні (різниця не більше 50%)

    final heightDiff = (a.bounds.height - b.bounds.height).abs() / avgHeight;

    return horizontalDist < avgHeight * 0.5 &&
        verticalOverlap > -avgHeight * 0.3 &&
        heightDiff < 0.5;
  }

  /// Розділення злитих компонентів (декілька символів в одному bounding box)
  Future<List<Rect>> _splitMergedComponents(
    img.Image binary,
    List<_Component> components,
  ) async {
    List<Rect> result = [];

    // Обчислюємо середню ширину символу для орієнтиру
    double avgCharWidth = _calculateAverageCharWidth(components);
    if (avgCharWidth == 0) avgCharWidth = 20; // значення за замовчуванням

    for (var comp in components) {
      final bounds = comp.bounds;
      final width = bounds.width;
      final height = bounds.height;

      // Якщо компонента занадто широка (більше ніж у 2 рази від середньої ширини)
      if (width > avgCharWidth * 2.2 && height > 10) {
        // Спроба розділити за вертикальною проекцією
        final splitBoxes = await _splitByVerticalProjection(
          binary,
          comp,
          avgCharWidth,
        );
        result.addAll(splitBoxes);
      } else {
        result.add(bounds);
      }
    }

    return result;
  }

  /// Обчислення середньої ширини символу
  double _calculateAverageCharWidth(List<_Component> components) {
    if (components.isEmpty) return 0;

    double sum = 0;
    int count = 0;

    for (var comp in components) {
      final w = comp.bounds.width;
      final h = comp.bounds.height;

      // Фільтруємо занадто малі або занадто великі компоненти
      if (w > 5 && w < 100 && h > 8 && h < 100) {
        sum += w;
        count++;
      }
    }

    return count > 0 ? sum / count : 0;
  }

  /// Розділення злитих символів за вертикальною проекцією
  Future<List<Rect>> _splitByVerticalProjection(
    img.Image binary,
    _Component comp,
    double avgCharWidth,
  ) async {
    List<Rect> result = [];
    final bounds = comp.bounds;

    // Вирізаємо область компоненти
    final int x1 = bounds.left.toInt();
    final int y1 = bounds.top.toInt();
    final int x2 = bounds.right.toInt();
    final int y2 = bounds.bottom.toInt();

    // Обчислюємо вертикальну проекцію (кількість чорних пікселів у кожному стовпці)
    List<int> projection = List.filled(x2 - x1 + 1, 0);

    for (int x = x1; x <= x2; x++) {
      for (int y = y1; y <= y2; y++) {
        if (x < binary.width && y < binary.height) {
          if (binary.getPixel(x, y).r.toInt() < 128) {
            projection[x - x1]++;
          }
        }
      }
    }

    List<int> smoothed = _smoothProjection(projection, windowSize: 3);

    List<int> splitPoints = _findSplitPoints(smoothed, height: bounds.height);

    if (splitPoints.isNotEmpty) {
      int prev = x1;
      for (int sp in splitPoints) {
        int splitX = x1 + sp;
        int newWidth = splitX - prev;

        if (newWidth > avgCharWidth * 0.4) {
          result.add(
            Rect.fromLTRB(
              prev.toDouble(),
              bounds.top,
              splitX.toDouble(),
              bounds.bottom,
            ),
          );
        }
        prev = splitX;
      }

      double lastWidth = bounds.right - prev;
      if (lastWidth > avgCharWidth * 0.4) {
        result.add(
          Rect.fromLTRB(
            prev.toDouble(),
            bounds.top,
            bounds.right,
            bounds.bottom,
          ),
        );
      }
    } else {
      result.add(bounds);
    }

    return result;
  }

  List<int> _smoothProjection(List<int> projection, {int windowSize = 3}) {
    if (projection.length < windowSize) return projection;

    List<int> smoothed = List.filled(projection.length, 0);
    int half = windowSize ~/ 2;

    for (int i = 0; i < projection.length; i++) {
      int sum = 0;
      int count = 0;

      for (int j = -half; j <= half; j++) {
        int idx = i + j;
        if (idx >= 0 && idx < projection.length) {
          sum += projection[idx];
          count++;
        }
      }

      smoothed[i] = sum ~/ count;
    }

    return smoothed;
  }

  List<int> _findSplitPoints(List<int> projection, {required double height}) {
    List<int> splits = [];
    if (projection.isEmpty) return splits;

    int maxVal = projection.reduce(max);
    int minVal = projection.reduce(min);
    int threshold = minVal + (maxVal - minVal) ~/ 3;

    bool inSplitZone = false;
    int splitStart = 0;

    for (int i = 0; i < projection.length; i++) {
      if (projection[i] < threshold) {
        if (!inSplitZone) {
          inSplitZone = true;
          splitStart = i;
        }
      } else {
        if (inSplitZone) {
          inSplitZone = false;
          int splitEnd = i;

          int minPos = splitStart;
          int minValue = projection[splitStart];

          for (int j = splitStart; j < splitEnd; j++) {
            if (projection[j] < minValue) {
              minValue = projection[j];
              minPos = j;
            }
          }

          if (splitEnd - splitStart > height * 0.3) {
            splits.add(minPos);
          }
        }
      }
    }

    return splits;
  }

  Future<bool> _requestPermission() async {
    if (await Permission.storage.request().isGranted) {
      return true;
    } else {
      if (await Permission.photos.request().isGranted ||
          await Permission.videos.request().isGranted) {
        return true;
      }
      return false;
    }
  }

  Future<void> _saveImageToGallery() async {
    if (_processedImage == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Немає обробленого зображення для збереження'),
        ),
      );
      return;
    }

    setState(() {
      _isSaving = true;
    });

    try {
      bool hasPermission = await _requestPermission();

      if (!hasPermission) {
        _showPermissionDialog();
        setState(() {
          _isSaving = false;
        });
        return;
      }

      final bytes = await _processedImage!.readAsBytes();

      final result = await ImageGallerySaverPlus.saveImage(
        bytes,
        quality: 100,
        name: 'processed_image_${DateTime.now().millisecondsSinceEpoch}',
      );

      if (result['isSuccess'] ?? false) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Зображення збережено в галерею'),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 2),
          ),
        );
      } else {
        throw Exception('Не вдалося зберегти зображення');
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Помилка збереження: $e'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      setState(() {
        _isSaving = false;
      });
    }
  }

  void _showPermissionDialog() {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('Потрібні дозволи'),
          content: const Text(
            'Для збереження зображень у галерею потрібен дозвіл. '
            'Будь ласка, надайте доступ у налаштуваннях.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Скасувати'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                openAppSettings();
              },
              child: const Text('Відкрити налаштування'),
            ),
          ],
        );
      },
    );
  }

  Future<File> _saveImage(img.Image image) async {
    final directory = await getTemporaryDirectory();
    final path =
        '${directory.path}/processed_${DateTime.now().millisecondsSinceEpoch}.png';
    final file = File(path);

    final png = img.encodePng(image);
    await file.writeAsBytes(png);

    return file;
  }

  Future<void> _saveMeasurementsToFile() async {
    if (_detectedSymbols.isEmpty) return;

    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/measurements.csv');

    final buffer = StringBuffer();
    buffer.writeln("x,y,width,height");

    for (var m in _detectedSymbols) {
      buffer.writeln(
        "${m.left},${m.top},${m.right - m.left},${m.bottom - m.top}}",
      );
    }

    await file.writeAsString(buffer.toString());

    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Файл збережено: ${file.path}')));
    }
  }

  Widget _buildImageView(File? imageFile, String title) {
    if (imageFile == null) {
      return Container(
        decoration: BoxDecoration(
          border: Border.all(color: Colors.grey.shade300),
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Center(child: Text('Немає зображення')),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.all(8.0),
          child: Text(
            title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return FutureBuilder<ui.Image>(
                future: _loadUiImage(imageFile),
                builder: (context, snapshot) {
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }

                  final image = snapshot.data!;

                  final scale = _calculateScaleToFit(
                    imageWidth: image.width,
                    imageHeight: image.height,
                    containerWidth: constraints.maxWidth,
                    containerHeight: constraints.maxHeight,
                  );

                  final scaledWidth = image.width * scale;
                  final scaledHeight = image.height * scale;

                  final offsetX = (constraints.maxWidth - scaledWidth) / 2;
                  final offsetY = (constraints.maxHeight - scaledHeight) / 2;

                  return ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Stack(
                      children: [
                        PhotoView(
                          controller: _photoController,
                          backgroundDecoration: BoxDecoration(
                            color: Colors.grey.withValues(alpha: .2),
                          ),
                          imageProvider: FileImage(imageFile),
                          maxScale: PhotoViewComputedScale.covered * 4,
                          minScale: PhotoViewComputedScale.contained,
                        ),

                        ...List.generate(_detectedSymbols.length, (i) {
                          final rect = _detectedSymbols[i];

                          final scaledRect = Rect.fromLTWH(
                            offsetX +
                                rect.left * scale * _photoScale +
                                _photoPosition.dx,
                            offsetY +
                                rect.top * scale * _photoScale +
                                _photoPosition.dy,
                            rect.width * scale * _photoScale,
                            rect.height * scale * _photoScale,
                          );

                          return Positioned(
                            left: scaledRect.left,
                            top: scaledRect.top,
                            width: scaledRect.width,
                            height: scaledRect.height,
                            child: GestureDetector(
                              onPanDown: (_) {
                                setState(() {
                                  _hoveredIndex = i;
                                });
                              },
                              onPanEnd: (_) {
                                setState(() {
                                  _hoveredIndex = null;
                                });
                              },
                              child: Container(
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: _hoveredIndex == i
                                        ? Colors.green
                                        : Colors.red,
                                    width: 2,
                                  ),
                                ),
                              ),
                            ),
                          );
                        }),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  double _calculateScaleToFit({
    required int imageWidth,
    required int imageHeight,
    required double containerWidth,
    required double containerHeight,
  }) {
    final scaleX = containerWidth / imageWidth;
    final scaleY = containerHeight / imageHeight;

    return scaleX < scaleY ? scaleX : scaleY;
  }

  Future<ui.Image> _loadUiImage(File file) async {
    final bytes = await file.readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    return frame.image;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Text Recognition & Measurement'),
        centerTitle: true,
        elevation: 2,
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Row(
          children: [
            Expanded(
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _pickImage,
                          icon: const Icon(Icons.upload_file),
                          label: const Text('Завантажити'),
                          style: ElevatedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _originalImage != null && !_isProcessing
                              ? _processImage
                              : null,
                          icon: _isProcessing
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.auto_awesome),
                          label: Text(
                            _isProcessing ? 'Обробка...' : 'Обробити',
                          ),
                          style: ElevatedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Expanded(
                    child: Column(
                      children: [
                        Expanded(
                          child: _buildImageView(
                            _originalImage,
                            'Оригінальне зображення',
                          ),
                        ),
                        Expanded(
                          child: _buildImageView(
                            _processedImage,
                            'Оброблене зображення',
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton(
                          onPressed: _detectSymbols,
                          child: const Text('Знайти символи'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ElevatedButton(
                          onPressed: _saveMeasurementsToFile,
                          child: const Text('Зберегти виміри'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),

                  const SizedBox(height: 8),
                  ElevatedButton.icon(
                    icon: _isSaving
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_alt),
                    onPressed: _isSaving ? null : _saveImageToGallery,
                    label: Text(
                      _isSaving ? 'Збереження...' : 'Зберегти в галерею',
                    ),
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size(double.infinity, 48),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(width: 16),
            Expanded(
              child: Column(
                children: [
                  if (_measurementResult.isNotEmpty)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade300),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: SelectableText(
                        _measurementResult,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  SizedBox(height: 12),
                  if (_recognizedTexts.isNotEmpty)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      margin: const EdgeInsets.only(top: 6),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade300),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: SelectableText(
                        "Розпізнаний текст:\n${_recognizedTexts.asMap().entries.map((e) {
                          return e.value;
                        }).join(" | ")}",
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  if (_hoveredIndex != null &&
                      _hoveredIndex! < _detectedSymbols.length)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(top: 12),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.green.withValues(alpha: .1),
                        border: Border.all(color: Colors.green),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        "Виміри для символу ${_hoveredIndex! + 1}:\n" +
                            "x: ${_detectedSymbols[_hoveredIndex!].left.toInt()}, "
                                "y: ${_detectedSymbols[_hoveredIndex!].top.toInt()}, "
                                "width: ${_detectedSymbols[_hoveredIndex!].width.toInt()}, "
                                "height: ${_detectedSymbols[_hoveredIndex!].height.toInt()}, "
                                "Значення: ${_recognizedTexts.length > _hoveredIndex! ? _recognizedTexts[_hoveredIndex!] : "N/A"}",
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Component {
  final Rect bounds;
  final List<Point<int>> pixels;
  final int pixelCount;

  _Component({
    required this.bounds,
    required this.pixels,
    required this.pixelCount,
  });
}

class _SymbolsPainter extends CustomPainter {
  final List<Rect> symbols;
  final int imageWidth;
  final int imageHeight;
  final double scale;
  final Offset offset;

  _SymbolsPainter({
    required this.symbols,
    required this.imageWidth,
    required this.imageHeight,
    required this.scale,
    required this.offset,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.red
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;

    for (final rect in symbols) {
      final scaledRect = Rect.fromLTWH(
        offset.dx + rect.left * scale,
        offset.dy + rect.top * scale,
        rect.width * scale,
        rect.height * scale,
      );
      canvas.drawRect(scaledRect, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SymbolsPainter oldDelegate) {
    return oldDelegate.symbols != symbols ||
        oldDelegate.scale != scale ||
        oldDelegate.offset != offset;
  }
}
