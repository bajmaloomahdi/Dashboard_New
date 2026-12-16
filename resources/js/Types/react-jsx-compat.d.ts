import type { JSX as ReactJSX } from 'react';

declare global {
    // Older dependency declarations still reference React's JSX element as a global type.
    namespace JSX {
        type Element = ReactJSX.Element;
        interface IntrinsicElements extends ReactJSX.IntrinsicElements {}
    }
}
