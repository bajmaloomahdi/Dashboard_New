import { ConfigProvider, Table as AntTable, type TableProps } from 'antd';
import { useContext } from 'react';
import GridHorizontalScroll from './GridHorizontalScroll';
import { GridThemeBoundary, GridThemeButton } from './GridTheme';

function GridTable<Row extends object>({ themeControl = true, ...props }: TableProps<Row> & { themeControl?: boolean }) {
    const { getPrefixCls } = useContext(ConfigProvider.ConfigContext);
    const tableClass = getPrefixCls('table', props.prefixCls);
    const prefix = globalThis.CSS?.escape(tableClass) ?? tableClass;
    const table = (
        <GridHorizontalScroll viewportSelector={`.${prefix}-container > :is(.${prefix}-body, .${prefix}-content)`}>
            <AntTable<Row> {...props} />
        </GridHorizontalScroll>
    );
    if (!themeControl) return table;

    return (
        <GridThemeBoundary>
            <div style={{ marginBlockEnd: 8 }}><GridThemeButton /></div>
            {table}
        </GridThemeBoundary>
    );
}

GridTable.Summary = AntTable.Summary;

export default GridTable;
