
import 'package:flutter_test/flutter_test.dart';

import 'package:skylane/data/home_cards.dart';

void main() {

test('otherRoutes order', () {

final ids = HomeCards.defaults;

expect(ids.indexOf(HomeCards.otherRoutes), greaterThan(ids.indexOf(HomeCards.exit)));

expect(ids.indexOf(HomeCards.otherRoutes), lessThan(ids.indexOf(HomeCards.network)));

});

test('connection E F G round trip', () {

for (final s in [HomeCardCollapsedStyle.connectionE, HomeCardCollapsedStyle.connectionF, HomeCardCollapsedStyle.connectionG]) { expect(HomeCardCollapsedStyle.fromName(s.name), s); }
});

}

