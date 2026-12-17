// Origin for the ocean/social service. The Star-bound `/api/island/claim`
// call and its sequential-number reward were removed: the island keeps its
// local keepsake display only.

import 'package:flutter_riverpod/flutter_riverpod.dart';

const defaultWhaleIslandOrigin = 'https://go.chimneys.ai';

final whaleIslandOriginProvider = Provider<Uri>((_) {
  const configured = String.fromEnvironment('DSH_WHALE_ISLAND_ORIGIN', defaultValue: defaultWhaleIslandOrigin);
  return Uri.tryParse(configured) ?? Uri.parse(defaultWhaleIslandOrigin);
});
