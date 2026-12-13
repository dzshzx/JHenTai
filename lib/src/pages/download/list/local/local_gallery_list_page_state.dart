import 'package:jhentai/src/mixin/scroll_to_top_state_mixin.dart';

import '../../../../service/local_gallery_service.dart';
import '../../../../widget/fade_slide_widget.dart';

class LocalGalleryListPageState with Scroll2TopStateMixin {
  String currentPath = LocalGalleryService.rootPath;

  final removals = FadeSlideRemovalController();
}
