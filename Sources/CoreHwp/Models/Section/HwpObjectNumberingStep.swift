/// 해석하지 않은 컨트롤이 그림·표·수식 번호에 미치는 몫.
///
/// 한글은 도형도, 그 안의 글에 놓인 표도 센다. 이 몫을 잃으면 뒤에 오는 캡션의 번호가 저장된 값보다
/// 작아진다.
package enum HwpObjectNumberingStep: HwpPrimitive {
    /// 번호 종류가 있는 개체 하나
    case object(HwpCommonCtrlNumberingCategory)
    /// 새 번호 지정
    case newNumber(HwpAutoNumberKind, UInt16)
}
